import 'dart:io';

import 'package:convenient_test/convenient_test.dart';
import 'package:convenient_test_dev/convenient_test_dev.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// Run explicitly from the example package. The checkout assertion is expected
// to fail so the saved report demonstrates a failed run with screenshots.
Future<void> main() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  const fontPath =
      '../../convenient_test_manager/fonts/Roboto_Mono/RobotoMono-Regular.ttf';
  final font = FontLoader('ReportDemo')
    ..addFont(File(fontPath).readAsBytes().then(ByteData.sublistView));
  await font.load();

  await convenientTestMain(_Shop(), () {
    tTestWidgets('Guest checkout shows the order', (t) async {
      goldenFileComparator = EnhancedLocalFileComparator.configFromCurrent();
      await t.visit('/checkout');
      await find.text('Order summary').should(findsOneWidget);
    });
  }, executionEnv: ExecutionEnv.widgetTest);
}

class _Shop extends ConvenientTestSlot {
  final _navigator = GlobalKey<NavigatorState>();

  @override
  Future<void> appMain(AppMainExecuteMode mode) async {
    runApp(
      ConvenientTestWrapperWidget(
        child: MaterialApp(
          navigatorKey: _navigator,
          debugShowCheckedModeBanner: false,
          theme: ThemeData(
            colorSchemeSeed: Colors.indigo,
            fontFamily: 'ReportDemo',
          ),
          home: const _ShopPage(
            title: 'Shopping cart',
            message: 'Your order is ready for checkout.',
          ),
          routes: {
            '/checkout': (_) => const _ShopPage(
              title: 'Sign in',
              message: 'Sign in to continue to checkout.',
            ),
          },
        ),
      ),
    );
  }

  @override
  BuildContext? getNavContext(ConvenientTest t) => _navigator.currentContext;
}

class _ShopPage extends StatelessWidget {
  const _ShopPage({required this.title, required this.message});

  final String title;
  final String message;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(title), automaticallyImplyLeading: false),
    body: Center(child: Text(message)),
  );
}
