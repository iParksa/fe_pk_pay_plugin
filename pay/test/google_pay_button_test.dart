import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pay/pay.dart';

const String _canalEventos = 'plugins.flutter.io/pay/payment_result';
const StandardMethodCodec _codec = StandardMethodCodec();

/// Lado nativo de mentira: apunta lo que recibe el canal de resultados y cuántas veces se abre Google Pay
class _Nativo {
  _Nativo(this.tester) {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel(_canalEventos), (call) async {
      canal.add(call.method);
      return null;
    });
    messenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/pay'), (call) async {
      if (call.method == 'userCanPay') return true;
      if (call.method == 'showPaymentSelector') {
        if (rechazaHoja) throw PlatformException(code: 'illegalEventChannelState');
        hojasAbiertas++;
        final items = (call.arguments as Map<Object?, Object?>)['payment_items'] as List<Object?>;
        ultimoImporte = (items.single as Map<Object?, Object?>)['amount'] as String?;
      }
      return '{}';
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (call) async {
      if (call.method == 'create') return 1;
      if (call.method == 'resize') {
        final args = call.arguments as Map<Object?, Object?>;
        return <Object?, Object?>{'width': args['width'], 'height': args['height']};
      }
      return null;
    });
  }

  final WidgetTester tester;
  final List<String> canal = [];
  int hojasAbiertas = 0;
  bool rechazaHoja = false;
  String? ultimoImporte;

  Future<void> devuelveToken() async {
    final sobre = _codec.encodeSuccessEnvelope(jsonEncode({'ok': true}));
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(_canalEventos, sobre, (_) {});
    await tester.pump();
  }

  Future<void> devuelveError(String codigo) async {
    final sobre = _codec.encodeErrorEnvelope(code: codigo);
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(_canalEventos, sobre, (_) {});
    await tester.pump();
  }
}

final _config = PaymentConfiguration.fromJsonString('{"provider": "google_pay", "data": {}}');

Widget _boton(
  String id,
  Map<String, int> resultados, {
  List<Object?>? errores,
  String importe = '2.80',
  Object? idPago,
  Future<bool> Function()? antes,
}) =>
    GooglePayButton(
      key: ValueKey(id),
      paymentConfiguration: _config,
      paymentItems: [PaymentItem(label: 'Total', amount: importe, status: PaymentItemStatus.final_price)],
      paymentId: idPago,
      beforePay: antes,
      onPaymentResult: (_) => resultados[id] = (resultados[id] ?? 0) + 1,
      onError: errores?.add,
    );

VoidCallback _onPressed(WidgetTester tester, String id) => tester
    .widget<RawGooglePayButton>(find.descendant(of: find.byKey(ValueKey(id)), matching: find.byType(RawGooglePayButton)))
    .onPressed!;

Future<void> _pulsar(WidgetTester tester, VoidCallback onPressed) async {
  onPressed();
  await tester.pump();
  await tester.pump();
}

void main() {
  // El botón se recrea en el mismo frame cuando la pantalla cambia de layout (p. ej. al abrirse el teclado)
  testWidgets('Google Pay sigue abriendo y cobrando si el botón se recrea', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final nativo = _Nativo(tester);
    final Map<String, int> resultados = {};
    final List<Object?> errores = [];
    Widget pantalla(bool baja) => MaterialApp(
          home: Scaffold(
            body: baja
                ? SingleChildScrollView(child: Column(children: [_boton('A', resultados, errores: errores)]))
                : Column(children: [_boton('A', resultados, errores: errores)]),
          ),
        );

    await tester.pumpWidget(pantalla(false));
    await tester.pumpWidget(pantalla(true));
    await tester.pumpWidget(pantalla(false));
    await tester.pumpAndSettle();
    expect(nativo.canal, ['listen'], reason: 'recrear el botón no debe cerrar el canal');

    await _pulsar(tester, _onPressed(tester, 'A'));
    expect(nativo.hojasAbiertas, 1);
    await nativo.devuelveToken();
    expect(resultados, {'A': 1});

    await _pulsar(tester, _onPressed(tester, 'A'));
    await nativo.devuelveError('paymentCanceled');
    expect(errores.single, isA<PlatformException>().having((e) => e.code, 'code', 'paymentCanceled'));

    // Sin ningún botón en pantalla, el canal se cierra
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pumpAndSettle();
    expect(nativo.canal, ['listen', 'cancel']);

    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('El resultado de Google Pay solo llega al botón que abrió el pago', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final nativo = _Nativo(tester);
    final Map<String, int> resultados = {};
    Widget pantalla(List<String> botones) => MaterialApp(
          home: Scaffold(body: Column(children: [for (final id in botones) _boton(id, resultados)])),
        );

    await tester.pumpWidget(pantalla(['A', 'B']));
    await tester.pumpAndSettle();

    // La vista nativa se queda con el onPressed del widget con el que se creó, aunque la pantalla se repinte
    final VoidCallback pulsarA = _onPressed(tester, 'A');
    await tester.pumpWidget(pantalla(['A', 'B']));
    await _pulsar(tester, pulsarA);
    await nativo.devuelveToken();
    expect(resultados, {'A': 1}, reason: 'B está montado después, pero no abrió el pago');

    // El que abrió el pago desaparece con Google Pay abierto: el otro ni abre otro pago ni se queda con su token
    await _pulsar(tester, _onPressed(tester, 'A'));
    await tester.pumpWidget(pantalla(['B']));
    final int abiertas = nativo.hojasAbiertas;
    await _pulsar(tester, _onPressed(tester, 'B'));
    expect(nativo.hojasAbiertas, abiertas);
    await nativo.devuelveToken();
    expect(resultados, {'A': 1});

    await _pulsar(tester, _onPressed(tester, 'B'));
    await nativo.devuelveToken();
    expect(resultados, {'A': 1, 'B': 1});

    // Un resultado sin pago abierto no es de nadie
    await nativo.devuelveToken();
    expect(resultados, {'A': 1, 'B': 1});

    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('Con un pago de Google Pay pendiente no se abre otro', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final nativo = _Nativo(tester);
    final Map<String, int> resultados = {};
    final List<Object?> errores = [];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: Column(children: [_boton('A', resultados, errores: errores), _boton('B', resultados, errores: errores)])),
      ),
    );
    await tester.pumpAndSettle();

    // Dos pulsaciones seguidas, antes de que Google conteste a la primera
    await _pulsar(tester, _onPressed(tester, 'A'));
    await _pulsar(tester, _onPressed(tester, 'B'));
    expect(nativo.hojasAbiertas, 1);
    await nativo.devuelveToken();
    expect(resultados, {'A': 1});
    await nativo.devuelveToken();
    expect(resultados, {'A': 1}, reason: 'la segunda pulsación no abrió nada');

    // Contestado el primero, se puede volver a pagar
    await _pulsar(tester, _onPressed(tester, 'B'));
    expect(nativo.hojasAbiertas, 2);
    await nativo.devuelveError('paymentCanceled');
    expect(errores, hasLength(1));

    // Si la hoja no llega a abrirse, el intento no se queda bloqueando los siguientes
    nativo.rechazaHoja = true;
    await _pulsar(tester, _onPressed(tester, 'A'));
    expect(errores, hasLength(2));
    nativo.rechazaHoja = false;
    await _pulsar(tester, _onPressed(tester, 'A'));
    expect(nativo.hojasAbiertas, 3);
    await nativo.devuelveToken();
    expect(resultados, {'A': 2});

    debugDefaultTargetPlatformOverride = null;
  });

  // P. ej. el teclado se cierra justo al abrirse la hoja de Google y la pantalla cambia de layout
  testWidgets('Si el botón se recrea con Google Pay abierto, el pago llega al del mismo pago', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final nativo = _Nativo(tester);
    final Map<String, int> resultados = {};
    Widget pantalla(bool baja, Object? idPago) => MaterialApp(
          home: Scaffold(
            body: baja
                ? SingleChildScrollView(child: Column(children: [_boton('A', resultados, idPago: idPago)]))
                : Column(children: [_boton('A', resultados, idPago: idPago)]),
          ),
        );

    await tester.pumpWidget(pantalla(true, 'tique'));
    await tester.pumpAndSettle();
    await _pulsar(tester, _onPressed(tester, 'A'));
    await tester.pumpWidget(pantalla(false, 'tique'));
    await tester.pumpAndSettle();
    await nativo.devuelveToken();
    expect(resultados, {'A': 1});
    expect(nativo.canal, ['listen']);

    // Sin identidad de pago no se puede saber si el botón nuevo es el mismo pago: no se le da
    await tester.pumpWidget(pantalla(true, null));
    await tester.pumpAndSettle();
    await _pulsar(tester, _onPressed(tester, 'A'));
    await tester.pumpWidget(pantalla(false, null));
    await tester.pumpAndSettle();
    await nativo.devuelveToken();
    expect(resultados, {'A': 1});

    debugDefaultTargetPlatformOverride = null;
  });

  // En Android la vista nativa se queda con el onPressed del primer pintado
  testWidgets('Si el importe cambia antes de pulsar, Google Pay se abre con el nuevo', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final nativo = _Nativo(tester);
    final Map<String, int> resultados = {};
    final List<Object?> errores = [];
    Widget pantalla(String importe) => MaterialApp(
          home: Scaffold(body: _boton('A', resultados, errores: errores, importe: importe, idPago: 'tique')),
        );

    await tester.pumpWidget(pantalla('2.80'));
    await tester.pumpAndSettle();
    final VoidCallback primerOnPressed = _onPressed(tester, 'A');
    await tester.pumpWidget(pantalla('3.50'));

    await _pulsar(tester, primerOnPressed);
    await tester.pump();
    expect(nativo.ultimoImporte, '3.50');
    await nativo.devuelveToken();
    expect(resultados, {'A': 1});
    expect(errores, isEmpty);

    // Y se puede volver a pagar
    await _pulsar(tester, primerOnPressed);
    await tester.pump();
    await nativo.devuelveToken();
    expect(resultados, {'A': 2});

    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('Si el pago cambia con Google Pay abierto, no se cobra y se avisa', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final nativo = _Nativo(tester);
    final Map<String, int> resultados = {};
    final List<Object?> errores = [];
    Widget pantalla(String importe, Object idPago) => MaterialApp(
          home: Scaffold(body: _boton('A', resultados, errores: errores, importe: importe, idPago: idPago)),
        );

    // Mismo botón, otro importe
    await tester.pumpWidget(pantalla('2.80', 'tique'));
    await tester.pumpAndSettle();
    await _pulsar(tester, _onPressed(tester, 'A'));
    await tester.pumpWidget(pantalla('3.50', 'tique'));
    await nativo.devuelveToken();
    expect(resultados, isEmpty);
    expect(errores.single, isA<PlatformException>().having((e) => e.code, 'code', 'paymentRequestChanged'));

    // Mismo botón, otro pago
    await _pulsar(tester, _onPressed(tester, 'A'));
    await tester.pumpWidget(pantalla('3.50', 'otro tique'));
    await nativo.devuelveToken();
    expect(resultados, isEmpty);
    expect(errores, hasLength(2));

    // Sin cambios, cobra
    await _pulsar(tester, _onPressed(tester, 'A'));
    await nativo.devuelveToken();
    expect(resultados, {'A': 1});

    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('El pago pendiente sigue bloqueando aunque no quede ningún botón', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final nativo = _Nativo(tester);
    final Map<String, int> resultados = {};
    Widget pantalla([Widget? boton]) => MaterialApp(home: Scaffold(body: boton ?? const SizedBox()));

    await tester.pumpWidget(pantalla(_boton('A', resultados, idPago: 'tique')));
    await tester.pumpAndSettle();
    await _pulsar(tester, _onPressed(tester, 'A'));

    // Se va la pantalla con la hoja abierta y entra otra con otro pago del mismo importe
    await tester.pumpWidget(pantalla());
    await tester.pumpWidget(pantalla(_boton('B', resultados, idPago: 'otro tique')));
    await tester.pumpAndSettle();
    expect(nativo.canal, ['listen'], reason: 'con una respuesta por llegar el canal no se cierra');
    await _pulsar(tester, _onPressed(tester, 'B'));
    expect(nativo.hojasAbiertas, 1);

    // La respuesta del pago de A no es para B
    await nativo.devuelveToken();
    expect(resultados, isEmpty);

    await _pulsar(tester, _onPressed(tester, 'B'));
    expect(nativo.hojasAbiertas, 2);
    await nativo.devuelveToken();
    expect(resultados, {'B': 1});

    debugDefaultTargetPlatformOverride = null;
  });

  // P. ej. la validación enseña un diálogo y mientras tanto cambia el importe o el layout
  testWidgets('Tras la validación, Google Pay se abre con los datos al día', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final nativo = _Nativo(tester);
    final Map<String, int> resultados = {};
    int validaciones = 0;
    late Completer<bool> validacion;
    Future<bool> antes() {
      validaciones++;
      return validacion.future;
    }

    Widget pantalla(String importe, {bool baja = false}) {
      final Widget boton = _boton('A', resultados, importe: importe, idPago: 'tique', antes: antes);
      return MaterialApp(
        home: Scaffold(
          body: baja ? SingleChildScrollView(child: Column(children: [boton])) : Column(children: [boton]),
        ),
      );
    }

    // Cambia el importe mientras se valida
    await tester.pumpWidget(pantalla('2.80'));
    await tester.pumpAndSettle();
    validacion = Completer<bool>();
    await _pulsar(tester, _onPressed(tester, 'A'));
    await tester.pumpWidget(pantalla('3.50'));
    validacion.complete(true);
    await tester.pump();
    await tester.pump();
    expect(nativo.ultimoImporte, '3.50');
    await nativo.devuelveToken();
    expect(resultados, {'A': 1});

    // La pantalla recrea el botón mientras se valida
    validacion = Completer<bool>();
    await _pulsar(tester, _onPressed(tester, 'A'));
    await tester.pumpWidget(pantalla('4.10', baja: true));
    await tester.pumpAndSettle();
    validacion.complete(true);
    await tester.pump();
    await tester.pump();
    expect(nativo.ultimoImporte, '4.10');
    await nativo.devuelveToken();
    expect(resultados, {'A': 2});
    expect(validaciones, 2, reason: 'una validación por pulsación');

    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('El pago pendiente solo lo cierra la respuesta de Google, y avisa si tarda', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final nativo = _Nativo(tester);
    final Map<String, int> resultados = {};
    final List<Object?> errores = [];
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: _boton('A', resultados, errores: errores))));
    await tester.pumpAndSettle();

    await _pulsar(tester, _onPressed(tester, 'A'));
    // Salir y volver a la app no dice que la hoja haya terminado
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(seconds: 2));
    await _pulsar(tester, _onPressed(tester, 'A'));
    expect(nativo.hojasAbiertas, 1);
    expect(errores, isEmpty, reason: 'un doble toque no es un error');

    // Si se puede pulsar pasado un rato, la hoja no está: se avisa, pero no se abre otra
    await tester.pump(const Duration(seconds: 4));
    await _pulsar(tester, _onPressed(tester, 'A'));
    expect(nativo.hojasAbiertas, 1);
    expect(errores.single, isA<PlatformException>().having((e) => e.code, 'code', 'paymentInProgress'));

    // Llega la respuesta: es de ese pago, y ya se puede volver a pagar
    await nativo.devuelveToken();
    expect(resultados, {'A': 1});
    await _pulsar(tester, _onPressed(tester, 'A'));
    expect(nativo.hojasAbiertas, 2);
    await nativo.devuelveToken();
    expect(resultados, {'A': 2});

    debugDefaultTargetPlatformOverride = null;
  });
}
