/// Replies that draw each kind of visual answer.
class Sample {
  const Sample(this.ask, this.reply, {this.streaming = false});

  final String ask;
  final String reply;

  /// Still being written.
  final bool streaming;
}

const designSamples = [
  Sample('How did my electricity bill change?', '''
```chart
{"type":"line","title":"Electricity bill","subtitle":"July to December","unit":"\$","labels":["Jul","Aug","Sep","Oct","Nov","Dec"],"series":[{"name":"Bill","data":[94,101,83,61,48,45]}]}
```

Your bill has more than halved since August.'''),
  Sample('Where does my money go?', '''
```chart
{"type":"bar","title":"Spending in December","unit":"\$","labels":["Rent","Groceries","Transport","Eating out","Phone"],"series":[{"data":[820,398,146,118,35]}]}
```

Rent is more than half of the \$1,517 you spent.'''),
  Sample('How do I spend a normal day?', '''
```chart
{"type":"pie","title":"A day, in hours","unit":"h","labels":["Sleep","Work","Free time","Travel and meals"],"series":[{"data":[8,8,5,3]}]}
```

Sleep and work take two thirds of it.'''),
  Sample('Train or plane to Lyon?', '''
| | Train | Plane |
|---|---|---|
| Price | \$38 ✓ | \$92 |
| Door to door | 5 h 10 | 3 h 40 ✓ |
| Bags included | 2 ✓ | 1 |
| Can you work | Yes ✓ | Hardly |

The train, unless the 90 minutes matter.'''),
  Sample('How do I clean a kettle?', '''
```steps
Clean a kettle
Fill it halfway | Equal parts water and white vinegar
Boil, then wait an hour | Leave the lid closed
Pour it out and rinse | Three times with fresh water
Boil clean water once | Throw this water away
```

About 80 minutes, mostly waiting.'''),
  Sample('Explain the water cycle', '''
```cycle
The water cycle
The sun warms the sea
Water rises as vapour
Clouds form and cool
Rain falls and flows back
```

The same water goes round again and again.'''),
  Sample('Plan my move for this week', '''
```timeline
Your move
Today | Book the van ✓
Fri 2 Jan | Pack the kitchen
Sat 3 Jan | Pick up the keys
Sun 4 Jan | **Moving day**
```

Shall I add these to your calendar?'''),
  Sample('My internet is down, what now?', '''
```decide
Internet is down
Is the power light on?
Yes: Restart the router | Wait two minutes
No: Check the plug | Try another socket
Still offline? Call support
```

Tell me what the light shows and I will go on from there.'''),
];

String _chart(String json) => '```chart\n$json\n```';

final hardSamples = <(String, List<Sample>)>[
  (
    'long',
    [
      Sample(
        'Long category names',
        _chart(
          '{"type":"bar","title":"Where the household money went over the whole of last year","unit":"EUR","labels":["Rent and service charges","Groceries","Electricity, gas and water","Internationalisation"],"series":[{"data":[12840,4398,2146,35]}]}',
        ),
      ),
      Sample(
        'Many parts',
        _chart(
          '{"type":"pie","title":"Screen time","unit":"%","labels":["Messages","Video","Maps","Reading","Games","Everything else on the phone"],"series":[{"data":[34,41,4,12,6,3]}]}',
        ),
      ),
      Sample(
        'Columns and two series',
        _chart(
          '{"type":"column","title":"Sales","labels":["Q1","Q2","Q3","Q4"],"series":[{"name":"2025","data":[10,12,9,15]},{"name":"2026","data":[14,11,13,18]}]}',
        ),
      ),
      Sample(
        'Two series of rows, with negatives',
        _chart(
          '{"type":"bar","title":"Change on last month","unit":"\$","labels":["Food","Travel","Fun"],"series":[{"name":"October","data":[120,-80,40]},{"name":"November","data":[-60,30,95]}]}',
        ),
      ),
      Sample(
        'Columns, one series, below zero',
        _chart(
          '{"type":"column","title":"Balance","unit":"\$","labels":["Jan","Feb","Mar","Apr","May"],"series":[{"data":[320,-150,80,410,-40]}]}',
        ),
      ),
      Sample(
        'Three lines',
        _chart(
          '{"type":"line","title":"Temperature","unit":"°C","labels":["January","February","March","April","May","June"],"series":[{"name":"Lahore","data":[13,16,22,28,33,34]},{"name":"Lyon","data":[4,6,10,13,17,21]},{"name":"Oslo","data":[-4,-3,1,6,12,16]}]}',
        ),
      ),
      Sample('A wide table', '''
| Phone | Price | Weight | Battery | Camera | Charging | Water resistance |
|---|---|---|---|---|---|---|
| Model Alpha | \$499 ✓ | 187 g | 4,500 mAh | 50 MP | 25 W | IP68 ✓ |
| Model Beta | \$699 | 172 g ✓ | 5,000 mAh ✓ | 108 MP ✓ | 45 W ✓ | IP67 |'''),
      Sample('A table of yes marks', '''
| Feature | Free | Paid |
|---|---|---|
| Works without a connection | ✅ | ✅ |
| Shares a whole conversation with the people you choose | ❌ | ✅ |'''),
      Sample('Long steps', '''
```steps
Descale the machine before the first use in a hard water area
Read the manual's page about descaling and water hardness | Older machines need it every month, newer ones every three months, depending on the water
Internationalisation | Supercalifragilisticexpialidocious
```'''),
      Sample('Long cycle', '''
```cycle
The product development cycle
Research what people actually need
Design and prototype several approaches
Build, test and measure the chosen one
Release, listen and collect feedback
```'''),
      Sample('Six stages', '''
```cycle
Butterfly
Egg
Caterpillar
Chrysalis
Adult
Mating
Laying
```'''),
      Sample('Five stages', '''
```cycle
Habit loop
Cue
Craving
Response
Reward
Repeat
```'''),
      Sample('Long dates', '''
```timeline
Renovation
Monday 14 September 2026 | Order the materials and confirm the delivery window with the supplier ✓
In about three or four weeks | Paint
2027 | **Move back in**
```'''),
      Sample('Long decision', '''
```decide
The washing machine will not drain
Can you hear the pump running when the cycle reaches the drain?
Yes: Clean the filter behind the lower front panel | Put a shallow tray and towels underneath first
No: Disconnect the power and check the drain hose | Look for kinks, blockages and a connection that has slipped
If it still holds water, stop and call a repair technician
```'''),
    ],
  ),
  (
    'urdu',
    [
      Sample(
        'قطاریں',
        _chart(
          '{"type":"bar","title":"دسمبر کے اخراجات","unit":"Rs","labels":["کرایہ","راشن","سفر","باہر کھانا"],"series":[{"data":[45000,18000,6500,4200]}]}',
        ),
      ),
      Sample(
        'لکیر',
        _chart(
          '{"type":"line","title":"بجلی کا بل","unit":"Rs","labels":["جولائی","اگست","ستمبر","اکتوبر"],"series":[{"data":[9400,10100,8300,6100]}]}',
        ),
      ),
      Sample(
        'حصے',
        _chart(
          '{"type":"pie","title":"ایک دن، گھنٹوں میں","unit":"h","labels":["نیند","کام","فرصت","سفر اور کھانا"],"series":[{"data":[8,8,5,3]}]}',
        ),
      ),
      Sample('ٹیبل', '''
| | ٹرین | جہاز |
|---|---|---|
| کرایہ | 3,800 ✓ | 19,000 |
| وقت | 18 گھنٹے | 2 گھنٹے ✓ |'''),
      Sample('مراحل', '''
```steps
چائے بنانا
پانی ابالیں | دو کپ پانی لیں
پتی ڈالیں | ایک چمچ فی کپ
دودھ ملائیں
```'''),
      Sample('چکر', '''
```cycle
پانی کا چکر
سورج سمندر کو گرم کرتا ہے
پانی بھاپ بن کر اٹھتا ہے
بادل بنتے ہیں
بارش برستی ہے
```'''),
      Sample('وقت', '''
```timeline
گھر کی منتقلی
آج | گاڑی بک کریں ✓
جمعہ | باورچی خانہ باندھیں
اتوار | **منتقلی کا دن**
```'''),
      Sample('فیصلہ', '''
```decide
انٹرنیٹ بند ہے
کیا بتی جل رہی ہے؟
ہاں: راؤٹر دوبارہ چلائیں | دو منٹ انتظار کریں
نہیں: تار دیکھیں | دوسرا ساکٹ آزمائیں
پھر بھی بند ہو تو مدد کو فون کریں
```'''),
    ],
  ),
  (
    'half',
    const [
      Sample(
        'Title only',
        '```steps\nClean a kettle\nFill it ha',
        streaming: true,
      ),
      Sample(
        'Two steps and a half',
        '```steps\nClean a kettle\nFill it halfway | Equal parts water and white vinegar\nBoil, then wait an hour\nPour it o',
        streaming: true,
      ),
      Sample(
        'Cycle being written',
        '```cycle\nThe water cycle\nThe sun warms the sea\nWater rises as vapour\nClouds fo',
        streaming: true,
      ),
      Sample(
        'Timeline being written',
        '```timeline\nYour move\nToday | Book the van ✓\nFri 2 Jan | Pack the kitchen\nSat 3 J',
        streaming: true,
      ),
      Sample(
        'Question only',
        '```decide\nInternet is down\nIs the power light on?\nYes: Rest',
        streaming: true,
      ),
      Sample(
        'One answer',
        '```decide\nInternet is down\nIs the power light on?\nYes: Restart the router | Wait two minutes\nNo: Ch',
        streaming: true,
      ),
      Sample(
        'Table being written',
        '| | Train | Plane |\n|---|---|---|\n| Price | \$38 ✓ | \$92 |\n| Door to',
        streaming: true,
      ),
      Sample(
        'Chart being written',
        '```chart\n{"type":"bar","labels":["Re',
        streaming: true,
      ),
      Sample('Unreadable timeline', '''
```timeline
Your move
Book the van
Sun 4 Jan | **Moving day**
```'''),
      Sample('Unreadable decision', '''
```decide
Internet is down
Restart the router
```'''),
    ],
  ),
];
