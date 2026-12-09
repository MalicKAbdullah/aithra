import 'package:aithra/src/calibration/context_cost.dart';

const _mb = 1024 * 1024;

/// What Gemma 4 E2B cost on the CPU of the aithra_api37 emulator (4 GB,
/// `totalMem` 3914 MB), as ContextMeter logged it: owned memory peaked at
/// 1085 MB loaded with 4096 tokens and at 1816 MB with 10496, answering a
/// prompt of the size the app sends at 4096; ProcessMemory.budget was
/// 2499 MB.
const emulatorLowPeakBytes = 1085 * _mb;
const emulatorHighTokens = 10496;
const emulatorHighPeakBytes = 1816 * _mb;
const emulatorBudgetBytes = 2499 * _mb;

/// Owned before the model loaded, when it was measured.
const emulatorBaselineBytes = 217423872;

/// Owned when the low-memory killer killed Aithra loaded with 32000
/// tokens on that emulator (`2847244kB anon rss`).
const emulatorKilledBytes = 2847244 * 1024;

/// A Pixel 8's budget if the rest of the phone held what the emulator's
/// did: its `totalMem` (7578 MB) less the 1415 MB of the emulator's
/// 3914 MB that was not the emulator's budget.
const pixel8BudgetBytes = (7578 - (3914 - 2499)) * _mb;

ContextCost emulatorCpu({int budgetBytes = emulatorBudgetBytes}) => ContextCost(
  modelId: 'gemma4-e2b',
  fileSize: 2588147712,
  backendId: 'cpu',
  runtimeVersion: '0.19.1',
  measuredAt: DateTime(2026, 12, 9),
  lowTokens: 4096,
  lowPeakBytes: emulatorLowPeakBytes,
  highTokens: emulatorHighTokens,
  highPeakBytes: emulatorHighPeakBytes,
  budgetBytes: budgetBytes,
  checkedLimit: 32003,
);
