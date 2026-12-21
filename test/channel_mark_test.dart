import 'package:fluctio_android/chat/channel_mark.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('channelWatermark maps known channels and nulls the rest', () {
    expect(channelWatermark('wechat'), isNotNull);
    expect(channelWatermark('telegram'), isNotNull);
    expect(channelWatermark('qq'), isNotNull);
    expect(channelWatermark('discord'), isNotNull);
    expect(channelWatermark('slack'), isNotNull);
    expect(channelWatermark('feishu'), isNotNull);
    expect(channelWatermark('line'), isNotNull);
    expect(channelWatermark('heartbeat'), isNull);
    expect(channelWatermark(''), isNull);
    expect(channelWatermark('web'), isNull);
    expect(channelWatermark(null), isNull);
  });

  test('watermark offsets overshoot the padding to poke past the edge', () {
    final mark = channelWatermark('telegram', padX: 12, padY: 10);
    expect(mark!.right, -(12 + 6));
    expect(mark.bottom, -(10 + 8));
  });

  testWidgets('watermark subtree carries a positioned asset image', (tester) async {
    final mark = channelWatermark('wechat');
    expect(mark, isNotNull);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 200,
          height: 100,
          child: Stack(children: [const Text('bubble'), mark!]),
        ),
      ),
    ));
    await tester.pump();
    expect(find.byType(Image), findsOneWidget);
    final img = tester.widget<Image>(find.byType(Image));
    expect((img.image as AssetImage).assetName, 'assets/channels/wechat.png');
  });
}
