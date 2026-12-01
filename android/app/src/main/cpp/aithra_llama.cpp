// JNI bridge between dev.abdullah.aithra.engine.LlamaNative and llama.cpp.
//
// One Session owns a model, a context and a sampler-free state. The Kotlin
// side always sends the whole conversation; the session remembers which
// tokens its KV cache holds, and a chat reply (keep_context) prefills only
// what follows the longest prefix it shares with them.

#include <jni.h>
#include <android/log.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstring>
#include <string>
#include <vector>

#include "llama.h"

#define LOG_TAG "aithra_llama"
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, LOG_TAG, __VA_ARGS__)

namespace {

struct Session {
    llama_model *model = nullptr;
    llama_context *ctx = nullptr;
    int n_ctx = 0;
    int n_batch = 0;
    bool template_thinks = false;
    std::string tmpl;
    // Set from any thread to stop the running generation. ggml polls it
    // inside llama_decode, so a long prefill stops too.
    std::atomic<bool> abort{false};
    // The tokens whose keys and values sit in the context, at positions
    // 0..n-1 of sequence 0. Empty whenever that is not known exactly.
    std::vector<llama_token> cached;
};

// Drops everything in the context.
void forget(Session *s) {
    llama_memory_clear(llama_get_memory(s->ctx), true);
    s->cached.clear();
}

// Keeps the longest cached prefix of [tokens] (always leaving at least one
// token to decode, whose logits start the reply) and returns its length.
// Memories that cannot drop a tail (recurrent layers, sliding windows that
// already evicted it) refuse the removal; then nothing is kept.
size_t reuse_prefix(Session *s, const std::vector<llama_token> &tokens) {
    size_t keep = 0;
    while (keep < s->cached.size() && keep < tokens.size() && s->cached[keep] == tokens[keep]) ++keep;
    if (keep == tokens.size()) --keep;
    if (keep == 0 || !llama_memory_seq_rm(llama_get_memory(s->ctx), 0, (llama_pos) keep, -1)) {
        forget(s);
        return 0;
    }
    s->cached.resize(keep);
    return keep;
}

void throw_java(JNIEnv *env, const std::string &msg) {
    jclass cls = env->FindClass("java/lang/IllegalStateException");
    env->ThrowNew(cls, msg.c_str());
}

std::string to_string(JNIEnv *env, jstring s) {
    const char *chars = env->GetStringUTFChars(s, nullptr);
    std::string out(chars);
    env->ReleaseStringUTFChars(s, chars);
    return out;
}

// Java strings arrive as modified UTF-8 through GetStringUTFChars, which
// mangles characters outside the BMP; convert via getBytes("UTF-8") instead.
std::string to_utf8(JNIEnv *env, jstring s) {
    jclass str_cls = env->GetObjectClass(s);
    jmethodID get_bytes = env->GetMethodID(str_cls, "getBytes", "(Ljava/lang/String;)[B");
    jstring charset = env->NewStringUTF("UTF-8");
    auto bytes = (jbyteArray) env->CallObjectMethod(s, get_bytes, charset);
    jsize len = env->GetArrayLength(bytes);
    std::string out(len, '\0');
    env->GetByteArrayRegion(bytes, 0, len, reinterpret_cast<jbyte *>(&out[0]));
    env->DeleteLocalRef(bytes);
    env->DeleteLocalRef(charset);
    env->DeleteLocalRef(str_cls);
    return out;
}

std::vector<llama_token> tokenize(const llama_vocab *vocab, const std::string &text, bool add_special) {
    int n = -llama_tokenize(vocab, text.c_str(), (int32_t) text.size(), nullptr, 0, add_special, true);
    std::vector<llama_token> tokens(n);
    int got = llama_tokenize(vocab, text.c_str(), (int32_t) text.size(), tokens.data(), n, add_special, true);
    tokens.resize(got < 0 ? 0 : got);
    return tokens;
}

std::string piece(const llama_vocab *vocab, llama_token token) {
    char buf[256];
    int n = llama_token_to_piece(vocab, token, buf, sizeof(buf), 0, false);
    if (n < 0) {
        std::string big(-n, '\0');
        llama_token_to_piece(vocab, token, &big[0], -n, 0, false);
        return big;
    }
    return std::string(buf, n);
}

// Length of the longest prefix of s that ends on a complete UTF-8 sequence.
size_t complete_utf8_prefix(const std::string &s) {
    size_t i = s.size();
    size_t back = 0;
    while (i > 0 && back < 4) {
        unsigned char c = s[i - 1];
        if ((c & 0xC0) != 0x80) {
            size_t need = (c & 0x80) == 0 ? 1 : (c & 0xE0) == 0xC0 ? 2 : (c & 0xF0) == 0xE0 ? 3 : 4;
            return (back + 1 >= need) ? s.size() : i - 1;
        }
        --i;
        ++back;
    }
    return s.size();
}

double ms_since(std::chrono::steady_clock::time_point t0) {
    return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
}

std::string format_chat(Session *s, JNIEnv *env, jobjectArray roles, jobjectArray contents) {
    jsize n = env->GetArrayLength(roles);
    std::vector<std::string> role_store(n), content_store(n);
    std::vector<llama_chat_message> msgs(n);
    for (jsize i = 0; i < n; ++i) {
        auto r = (jstring) env->GetObjectArrayElement(roles, i);
        auto c = (jstring) env->GetObjectArrayElement(contents, i);
        role_store[i] = to_string(env, r);
        content_store[i] = to_utf8(env, c);
        env->DeleteLocalRef(r);
        env->DeleteLocalRef(c);
    }
    for (jsize i = 0; i < n; ++i) msgs[i] = {role_store[i].c_str(), content_store[i].c_str()};

    const char *tmpl = s->tmpl.empty() ? nullptr : s->tmpl.c_str();
    std::vector<char> buf(8192);
    int len = llama_chat_apply_template(tmpl, msgs.data(), msgs.size(), true, buf.data(), (int32_t) buf.size());
    if (len < 0) return std::string();
    if (len > (int) buf.size()) {
        buf.resize(len);
        len = llama_chat_apply_template(tmpl, msgs.data(), msgs.size(), true, buf.data(), (int32_t) buf.size());
    }
    std::string prompt(buf.data(), len);
    // Thinking-capable templates (Qwen3 family) answer directly when the
    // assistant turn opens with an empty think block.
    if (s->template_thinks) prompt += "<think>\n\n</think>\n\n";
    return prompt;
}

// Tokens of [msgs] rendered with the model's chat template, without BOS.
int count_rendered(Session *s, const std::vector<llama_chat_message> &msgs, bool add_assistant) {
    const char *tmpl = s->tmpl.empty() ? nullptr : s->tmpl.c_str();
    std::vector<char> buf(8192);
    int len = llama_chat_apply_template(tmpl, msgs.data(), msgs.size(), add_assistant, buf.data(), (int32_t) buf.size());
    if (len < 0) return -1;
    if (len > (int) buf.size()) {
        buf.resize(len);
        len = llama_chat_apply_template(tmpl, msgs.data(), msgs.size(), add_assistant, buf.data(), (int32_t) buf.size());
    }
    std::string text(buf.data(), len);
    if (add_assistant && s->template_thinks) text += "<think>\n\n</think>\n\n";
    return (int) tokenize(llama_model_get_vocab(s->model), text, false).size();
}

}  // namespace

extern "C" JNIEXPORT void JNICALL
Java_dev_abdullah_aithra_engine_LlamaNative_nativeInit(JNIEnv *, jobject) {
    llama_backend_init();
}

extern "C" JNIEXPORT jstring JNICALL
Java_dev_abdullah_aithra_engine_LlamaNative_nativeSystemInfo(JNIEnv *env, jobject) {
    return env->NewStringUTF(llama_print_system_info());
}

extern "C" JNIEXPORT jlong JNICALL
Java_dev_abdullah_aithra_engine_LlamaNative_nativeLoad(JNIEnv *env, jobject, jstring jpath, jint threads, jint n_ctx) {
    std::string path = to_string(env, jpath);
    llama_model_params mp = llama_model_default_params();
    llama_model *model = llama_model_load_from_file(path.c_str(), mp);
    if (!model) {
        throw_java(env, "llama.cpp could not load " + path);
        return 0;
    }
    llama_context_params cp = llama_context_default_params();
    cp.n_ctx = n_ctx;
    cp.n_batch = 512;
    cp.n_ubatch = 512;
    cp.n_threads = threads;
    cp.n_threads_batch = threads;
    llama_context *ctx = llama_init_from_model(model, cp);
    if (!ctx) {
        llama_model_free(model);
        throw_java(env, "llama.cpp could not create a context");
        return 0;
    }
    auto *s = new Session();
    s->model = model;
    s->ctx = ctx;
    llama_set_abort_callback(ctx, [](void *data) {
        return static_cast<Session *>(data)->abort.load();
    }, s);
    s->n_ctx = n_ctx;
    s->n_batch = 512;
    const char *t = llama_model_chat_template(model, nullptr);
    s->tmpl = t ? t : "";
    s->template_thinks = s->tmpl.find("<think>") != std::string::npos;
    LOGI("loaded %s threads=%d n_ctx=%d", path.c_str(), threads, n_ctx);
    return reinterpret_cast<jlong>(s);
}

extern "C" JNIEXPORT void JNICALL
Java_dev_abdullah_aithra_engine_LlamaNative_nativeFree(JNIEnv *, jobject, jlong handle) {
    auto *s = reinterpret_cast<Session *>(handle);
    llama_free(s->ctx);
    llama_model_free(s->model);
    delete s;
}

extern "C" JNIEXPORT jint JNICALL
Java_dev_abdullah_aithra_engine_LlamaNative_nativeContextSize(JNIEnv *, jobject, jlong handle) {
    return reinterpret_cast<Session *>(handle)->n_ctx;
}

extern "C" JNIEXPORT jint JNICALL
Java_dev_abdullah_aithra_engine_LlamaNative_nativeCountTokens(JNIEnv *env, jobject, jlong handle, jstring text) {
    auto *s = reinterpret_cast<Session *>(handle);
    return (jint) tokenize(llama_model_get_vocab(s->model), to_utf8(env, text), false).size();
}

// Returns [promptTokens, prefillMs, ttftMs, decodeTokens, decodeMs,
// aborted, reusedTokens, contextFull]; promptTokens counts the reused ones too.
extern "C" JNIEXPORT jdoubleArray JNICALL
Java_dev_abdullah_aithra_engine_LlamaNative_nativeGenerate(
        JNIEnv *env, jobject, jlong handle, jobjectArray roles, jobjectArray contents,
        jint max_tokens, jboolean ignore_eos, jfloat temperature, jint top_k, jfloat top_p, jboolean keep_context, jobject callback) {
    auto *s = reinterpret_cast<Session *>(handle);
    const llama_vocab *vocab = llama_model_get_vocab(s->model);

    std::string prompt = format_chat(s, env, roles, contents);
    if (prompt.empty()) {
        throw_java(env, "This model's chat template is not supported by llama.cpp");
        return nullptr;
    }
    std::vector<llama_token> tokens = tokenize(vocab, prompt, true);
    // No limit asked: the reply may use whatever the context has left.
    if (max_tokens < 0) max_tokens = s->n_ctx - (int) tokens.size();
    if (max_tokens <= 0 || (int) tokens.size() + max_tokens > s->n_ctx) {
        throw_java(env, "Prompt of " + std::to_string(tokens.size()) + " tokens does not fit the " +
                        std::to_string(s->n_ctx) + "-token context");
        return nullptr;
    }

    jclass cb_cls = env->GetObjectClass(callback);
    jmethodID on_token = env->GetMethodID(cb_cls, "onToken", "([B)Z");

    llama_sampler *smpl = llama_sampler_chain_init(llama_sampler_chain_default_params());
    if (temperature <= 0.0f) {
        llama_sampler_chain_add(smpl, llama_sampler_init_greedy());
    } else {
        llama_sampler_chain_add(smpl, llama_sampler_init_top_k(top_k));
        llama_sampler_chain_add(smpl, llama_sampler_init_top_p(top_p, 1));
        llama_sampler_chain_add(smpl, llama_sampler_init_temp(temperature));
        llama_sampler_chain_add(smpl, llama_sampler_init_dist(LLAMA_DEFAULT_SEED));
    }

    // Work that does not keep context (titles, memory, calibration) runs on
    // a cleared context, so its timings measure a whole prompt; the chat's
    // state is set aside in memory meanwhile and put back afterwards, so
    // the chat's next turn still prefills only its new message.
    std::vector<uint8_t> stash;
    std::vector<llama_token> stashed;
    size_t reused = 0;
    if (keep_context) {
        reused = reuse_prefix(s, tokens);
    } else {
        if (!s->cached.empty()) {
            stash.resize(llama_state_seq_get_size(s->ctx, 0));
            stash.resize(llama_state_seq_get_data(s->ctx, stash.data(), stash.size(), 0));
            stashed = s->cached;
        }
        forget(s);
    }
    auto restore = [&] {
        if (stashed.empty()) return;
        forget(s);
        if (llama_state_seq_set_data(s->ctx, stash.data(), stash.size(), 0) > 0) s->cached = stashed;
    };
    auto t0 = std::chrono::steady_clock::now();

    for (size_t i = reused; i < tokens.size() && !s->abort; i += s->n_batch) {
        int n = (int) std::min((size_t) s->n_batch, tokens.size() - i);
        if (llama_decode(s->ctx, llama_batch_get_one(tokens.data() + i, n)) != 0) {
            // A failed or aborted batch may have stored part of itself.
            forget(s);
            if (s->abort) break;
            restore();
            llama_sampler_free(smpl);
            throw_java(env, "llama_decode failed during prefill");
            return nullptr;
        }
        s->cached.insert(s->cached.end(), tokens.begin() + (long) i, tokens.begin() + (long) i + n);
    }
    double prefill_ms = ms_since(t0);
    double ttft_ms = 0;
    int decoded = 0;
    auto t_decode = std::chrono::steady_clock::now();
    std::string pending;
    bool stop = false;

    while (decoded < max_tokens && !stop && !s->abort) {
        llama_token tok = llama_sampler_sample(smpl, s->ctx, -1);
        if (decoded == 0) {
            ttft_ms = ms_since(t0);
            t_decode = std::chrono::steady_clock::now();
        }
        bool eog = llama_vocab_is_eog(vocab, tok);
        if (eog && !ignore_eos) break;
        if (!eog) {
            pending += piece(vocab, tok);
            size_t ready = complete_utf8_prefix(pending);
            if (ready > 0) {
                jbyteArray arr = env->NewByteArray((jsize) ready);
                env->SetByteArrayRegion(arr, 0, (jsize) ready, reinterpret_cast<const jbyte *>(pending.data()));
                jboolean keep = env->CallBooleanMethod(callback, on_token, arr);
                env->DeleteLocalRef(arr);
                pending.erase(0, ready);
                if (!keep) stop = true;
            }
        }
        if (llama_decode(s->ctx, llama_batch_get_one(&tok, 1)) != 0) {
            forget(s);
            break;
        }
        s->cached.push_back(tok);
        ++decoded;
    }
    double decode_ms = ms_since(t_decode);
    llama_sampler_free(smpl);
    restore();

    // The loop left because the tokens ran out while the model had more to say.
    bool context_full = decoded >= max_tokens && !stop && !s->abort && (int) tokens.size() + decoded >= s->n_ctx;
    double out[8] = {(double) tokens.size(), prefill_ms, ttft_ms, (double) decoded, decode_ms,
                     s->abort ? 1.0 : 0.0, (double) reused, context_full ? 1.0 : 0.0};
    jdoubleArray result = env->NewDoubleArray(8);
    env->SetDoubleArrayRegion(result, 0, 8, out);
    return result;
}

// -- Embeddings ---------------------------------------------------------------
//
// A separate model and context in embedding mode (EmbeddingGemma for
// cross-chat recall and document search). The pooling type comes from the
// model's metadata; a text is one sequence in one batch because the model
// attends both ways, so it is truncated to the context. Several texts share
// a batch as separate sequences: one decode per batch instead of one per
// text.

namespace {

// Sequences one decode may carry; texts are rarely short enough for more
// to fit the context.
constexpr int kEmbedSeqs = 16;

struct Embedder {
    llama_model *model = nullptr;
    llama_context *ctx = nullptr;
    int n_ctx = 0;
    int n_embd = 0;
    int n_seq = 0;
};

}  // namespace

// Whether llama.cpp can read the model at [path] (its architecture and
// vocabulary), without loading the weights.
extern "C" JNIEXPORT jboolean JNICALL
Java_dev_abdullah_aithra_engine_LlamaNative_nativeProbe(JNIEnv *env, jobject, jstring jpath) {
    std::string path = to_string(env, jpath);
    llama_model_params mp = llama_model_default_params();
    mp.vocab_only = true;
    llama_model *model = llama_model_load_from_file(path.c_str(), mp);
    if (!model) return JNI_FALSE;
    llama_model_free(model);
    return JNI_TRUE;
}

extern "C" JNIEXPORT jlong JNICALL
Java_dev_abdullah_aithra_engine_LlamaNative_nativeEmbedLoad(JNIEnv *env, jobject, jstring jpath, jint threads) {
    std::string path = to_string(env, jpath);
    llama_model *model = llama_model_load_from_file(path.c_str(), llama_model_default_params());
    if (!model) {
        throw_java(env, "llama.cpp could not load " + path);
        return 0;
    }
    int n_ctx = llama_model_n_ctx_train(model);
    llama_context_params cp = llama_context_default_params();
    cp.embeddings = true;
    cp.n_ctx = n_ctx;
    cp.n_batch = n_ctx;
    cp.n_ubatch = n_ctx;
    cp.n_seq_max = kEmbedSeqs;
    // Every sequence may use the whole context: a long text goes alone.
    cp.kv_unified = true;
    cp.n_threads = threads;
    cp.n_threads_batch = threads;
    llama_context *ctx = llama_init_from_model(model, cp);
    if (!ctx) {
        llama_model_free(model);
        throw_java(env, "llama.cpp could not create an embedding context");
        return 0;
    }
    if (llama_pooling_type(ctx) == LLAMA_POOLING_TYPE_NONE) {
        llama_free(ctx);
        llama_model_free(model);
        throw_java(env, "This model does not produce sentence embeddings");
        return 0;
    }
    auto *e = new Embedder();
    e->model = model;
    e->ctx = ctx;
    e->n_ctx = n_ctx;
    e->n_embd = llama_model_n_embd_out(model);
    e->n_seq = kEmbedSeqs;
    LOGI("embedder %s n_ctx=%d n_embd=%d", path.c_str(), n_ctx, e->n_embd);
    return reinterpret_cast<jlong>(e);
}

extern "C" JNIEXPORT void JNICALL
Java_dev_abdullah_aithra_engine_LlamaNative_nativeEmbedFree(JNIEnv *, jobject, jlong handle) {
    auto *e = reinterpret_cast<Embedder *>(handle);
    llama_free(e->ctx);
    llama_model_free(e->model);
    delete e;
}

// The pooled, L2-normalised embeddings of [texts], in order. Whole texts
// are packed into one llama_decode, each its own sequence, while they fit
// the context and its sequences; the encoder masks attention between
// sequences, so each embedding is the one the text would get alone.
extern "C" JNIEXPORT jobjectArray JNICALL
Java_dev_abdullah_aithra_engine_LlamaNative_nativeEmbedBatch(
        JNIEnv *env, jobject, jlong handle, jobjectArray jtexts) {
    auto *e = reinterpret_cast<Embedder *>(handle);
    const llama_vocab *vocab = llama_model_get_vocab(e->model);
    jsize n = env->GetArrayLength(jtexts);
    std::vector<std::vector<llama_token>> texts(n);
    for (jsize i = 0; i < n; ++i) {
        auto t = (jstring) env->GetObjectArrayElement(jtexts, i);
        texts[i] = tokenize(vocab, to_utf8(env, t), true);
        env->DeleteLocalRef(t);
        if ((int) texts[i].size() > e->n_ctx) texts[i].resize(e->n_ctx);
        if (texts[i].empty()) {
            throw_java(env, "Nothing to embed");
            return nullptr;
        }
    }
    const int cap = e->n_ctx;
    jobjectArray out = env->NewObjectArray(n, env->FindClass("[F"), nullptr);
    llama_batch batch = llama_batch_init(e->n_ctx, 0, 1);
    std::vector<float> v(e->n_embd);
    jsize next = 0;
    while (next < n) {
        const jsize first = next;
        batch.n_tokens = 0;
        // The first text always fits: it was truncated to the context.
        while (next < n && next - first < e->n_seq &&
               (batch.n_tokens == 0 || batch.n_tokens + (int) texts[next].size() <= cap)) {
            const auto seq = (llama_seq_id) (next - first);
            for (size_t p = 0; p < texts[next].size(); ++p) {
                const int k = batch.n_tokens++;
                batch.token[k] = texts[next][p];
                batch.pos[k] = (llama_pos) p;
                batch.n_seq_id[k] = 1;
                batch.seq_id[k][0] = seq;
                batch.logits[k] = 1;
            }
            ++next;
        }
        llama_memory_clear(llama_get_memory(e->ctx), true);
        if (llama_decode(e->ctx, batch) != 0) {
            llama_batch_free(batch);
            throw_java(env, "llama.cpp could not embed the text");
            return nullptr;
        }
        for (jsize i = first; i < next; ++i) {
            const float *embd = llama_get_embeddings_seq(e->ctx, (llama_seq_id) (i - first));
            if (!embd) {
                llama_batch_free(batch);
                throw_java(env, "llama.cpp could not embed the text");
                return nullptr;
            }
            double norm = 0;
            for (int d = 0; d < e->n_embd; ++d) norm += (double) embd[d] * embd[d];
            norm = std::sqrt(norm);
            for (int d = 0; d < e->n_embd; ++d) v[d] = norm > 0 ? (float) (embd[d] / norm) : embd[d];
            jfloatArray arr = env->NewFloatArray(e->n_embd);
            env->SetFloatArrayRegion(arr, 0, e->n_embd, v.data());
            env->SetObjectArrayElement(out, i, arr);
            env->DeleteLocalRef(arr);
        }
    }
    llama_batch_free(batch);
    return out;
}

// -- Token counts ---------------------------------------------------------------
//
// Per-turn counts let the app cache one number per message and plan the
// prompt exactly: a prompt costs promptOverhead + the sum of its turns.

// The tokens each turn adds to a prompt, template markup included. Some
// templates (Gemma) fold the system turn into the first user turn, so a
// system turn is measured as the difference it makes in front of one.
extern "C" JNIEXPORT jintArray JNICALL
Java_dev_abdullah_aithra_engine_LlamaNative_nativeCountTurns(
        JNIEnv *env, jobject, jlong handle, jobjectArray roles, jobjectArray contents) {
    auto *s = reinterpret_cast<Session *>(handle);
    jsize n = env->GetArrayLength(roles);
    std::vector<jint> out(n);
    const llama_chat_message empty_user = {"user", ""};
    int empty_user_tokens = count_rendered(s, {empty_user}, false);
    for (jsize i = 0; i < n; ++i) {
        auto r = (jstring) env->GetObjectArrayElement(roles, i);
        auto c = (jstring) env->GetObjectArrayElement(contents, i);
        std::string role = to_string(env, r);
        std::string content = to_utf8(env, c);
        env->DeleteLocalRef(r);
        env->DeleteLocalRef(c);
        llama_chat_message m = {role.c_str(), content.c_str()};
        int count = role == "system"
                ? count_rendered(s, {m, empty_user}, false) - empty_user_tokens
                : count_rendered(s, {m}, false);
        if (count < 0) {
            throw_java(env, "This model's chat template is not supported by llama.cpp");
            return nullptr;
        }
        out[i] = count;
    }
    jintArray arr = env->NewIntArray(n);
    env->SetIntArrayRegion(arr, 0, n, out.data());
    return arr;
}

// Tokens a prompt costs beyond its turns: BOS and the opening of the
// assistant's reply.
extern "C" JNIEXPORT jint JNICALL
Java_dev_abdullah_aithra_engine_LlamaNative_nativePromptOverhead(JNIEnv *, jobject, jlong handle) {
    auto *s = reinterpret_cast<Session *>(handle);
    const llama_chat_message user = {"user", "x"};
    int open = count_rendered(s, {user}, true) - count_rendered(s, {user}, false);
    int bos = llama_vocab_get_add_bos(llama_model_get_vocab(s->model)) ? 1 : 0;
    return open + bos;
}

extern "C" JNIEXPORT void JNICALL
Java_dev_abdullah_aithra_engine_LlamaNative_nativeSetAbort(JNIEnv *, jobject, jlong handle, jboolean abort) {
    reinterpret_cast<Session *>(handle)->abort = abort;
}
