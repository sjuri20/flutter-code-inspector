import 'package:flutter/material.dart';

import 'dev_tools/visual_code_inspector.dart';

void main() {
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Flutter Visual Code Inspector Demo',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF2563EB),
          brightness: Brightness.light,
        ),
        useMaterial3: true,
      ),
      builder: (context, child) {
        return VisualCodeInspector(
          child: child ?? const SizedBox.shrink(),
        );
      },
      home: const InspectorPlaygroundPage(),
    );
  }
}

class InspectorPlaygroundPage extends StatefulWidget {
  const InspectorPlaygroundPage({super.key});

  @override
  State<InspectorPlaygroundPage> createState() => _InspectorPlaygroundPageState();
}

class _InspectorPlaygroundPageState extends State<InspectorPlaygroundPage> {
  int _counter = 0;

  void _incrementCounter() {
    setState(() => _counter++);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFFAFAFA),
      appBar: AppBar(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        title: const Text(
          'Visual Code Inspector Playground',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(height: 1, color: Color(0xFFE4E4E7)),
        ),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: <Widget>[
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFE4E4E7)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    const Text(
                      'Playwright 스타일 실시간 위젯 편집기 테스트',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF09090B),
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      '우측 하단의 [Inspect] 버튼을 누른 뒤 아래 카드나 버튼을 클릭해 코드를 즉시 추출·수정하고 1단계 Undo로 복원해 보세요.',
                      style: TextStyle(
                        fontSize: 14,
                        height: 1.5,
                        color: Color(0xFF52525B),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: <Widget>[
                        FilledButton.icon(
                          onPressed: _incrementCounter,
                          icon: const Icon(Icons.add_rounded, size: 18),
                          label: Text('카운터 증가 ($_counter)'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () => setState(() => _counter = 0),
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('초기화'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: <Widget>[
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: const Color(0xFFEFF6FF),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: const Color(0xFFBFDBFE)),
                      ),
                      child: const Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            '수동 수치 편집',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF1E3A8A),
                            ),
                          ),
                          SizedBox(height: 6),
                          Text(
                            'padding, color, borderRadius 등을 직접 수정하고 저장해 보세요.',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: Color(0xFF1D4ED8),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF5F3FF),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: const Color(0xFFDDD6FE)),
                      ),
                      child: const Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            'AI 수정 + 1단계 Undo',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF4C1D95),
                            ),
                          ),
                          SizedBox(height: 6),
                          Text(
                            '자연어로 수정한 뒤 마음에 들지 않으면 [실행 취소]로 즉시 복원됩니다.',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: Color(0xFF6D28D9),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
