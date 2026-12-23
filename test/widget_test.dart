import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_code_inspector/main.dart';

void main() {
  testWidgets('VisualCodeInspector renders app and floating Inspect button',
      (WidgetTester tester) async {
    await tester.pumpWidget(const MyApp());

    expect(find.text('카운터 증가 (0)'), findsOneWidget);
    expect(find.text('Inspect'), findsOneWidget);

    await tester.tap(find.text('카운터 증가 (0)'));
    await tester.pump();

    expect(find.text('카운터 증가 (1)'), findsOneWidget);
  });
}
