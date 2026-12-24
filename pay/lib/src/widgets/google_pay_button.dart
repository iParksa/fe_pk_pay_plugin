// Copyright 2024 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

part of '../../pay.dart';

/// A widget to show the Google Pay button according to the rules and
/// constraints specified in [PayButton].
///
/// Example usage:
/// ```dart
/// GooglePayButton(
///   paymentConfiguration: _paymentConfiguration,
///   paymentItems: _paymentItems,
///   theme: GooglePayButtonTheme.dark,
///   type: GooglePayButtonType.pay,
///   margin: const EdgeInsets.only(top: 15.0),
///   onPaymentResult: onGooglePayResult,
///   loadingIndicator: const Center(
///     child: CircularProgressIndicator(),
///   ),
/// )
/// ```
class GooglePayButton extends PayButton {
  late final Widget _googlePayButton;

  /// Identifica el pago. Si la pantalla recrea el botón con Google Pay abierto, el resultado va al botón
  /// que tenga este mismo valor. Sin él, solo lo recibe el botón que abrió la hoja.
  final Object? paymentId;

  // Qué se cobra: si cambia con Google Pay abierto, lo que autorizó el usuario ya no vale
  late final String _firma;

  GooglePayButton({
    super.key,
    super.buttonProvider = PayProvider.google_pay,
    required final PaymentConfiguration paymentConfiguration,
    super.onPaymentResult,
    required List<PaymentItem> paymentItems,
    this.paymentId,
    int cornerRadius =
        (kIsWeb ? RawGooglePayButtonWeb.defaultButtonHeight : RawGooglePayButton.defaultButtonHeight) ~/ 2,
    GooglePayButtonTheme theme = GooglePayButtonTheme.dark,
    GooglePayButtonThemeWeb themeWeb = GooglePayButtonThemeWeb.dark,
    GooglePayButtonType type = GooglePayButtonType.buy,
    GooglePayButtonTypeWeb typeWeb = GooglePayButtonTypeWeb.buy,
    super.width = kIsWeb ? RawGooglePayButtonWeb.minimumButtonWidth : RawGooglePayButton.minimumButtonWidth,
    super.height = kIsWeb ? RawGooglePayButtonWeb.defaultButtonHeight : RawGooglePayButton.defaultButtonHeight,
    super.margin = EdgeInsets.zero,
    Future<bool> Function()? beforePay,
    super.onError,
    super.childOnError,
    super.loadingIndicator,
  })  : assert(width >= RawGooglePayButton.minimumButtonWidth),
        assert(height >= RawGooglePayButton.defaultButtonHeight),
        super(paymentConfiguration: paymentConfiguration) {
    _firma = '${paymentConfiguration.rawConfigurationData()}|'
        '${jsonEncode([for (final item in paymentItems) item.toMap()])}';
    _googlePayButton = kIsWeb
        ? RawGooglePayButtonWeb(
            paymentConfiguration: paymentConfiguration,
            cornerRadius: cornerRadius,
            theme: themeWeb,
            type: typeWeb,
            onPressed: _defaultOnPressed(beforePay, paymentItems))
        : RawGooglePayButton(
            paymentConfiguration: paymentConfiguration,
            cornerRadius: cornerRadius,
            theme: theme,
            type: type,
            onPressed: _defaultOnPressed(beforePay, paymentItems));
  }

  @override
  final List<TargetPlatform> _supportedPlatforms = [
    TargetPlatform.android,
    TargetPlatform.windows,
    TargetPlatform.linux,
    TargetPlatform.macOS
  ];

  @override
  late final Widget _payButton = _googlePayButton;

  @override
  final bool _collectPaymentResultSynchronously = kIsWeb;

  @override
  PayButton? get _botonActual => kIsWeb ? this : _GooglePayButtonState._botonMontado(this);

  @override
  bool _onPaymentStarted() => kIsWeb || _GooglePayButtonState._iniciar(this);

  @override
  void _onPaymentNotOpened() {
    if (!kIsWeb) _GooglePayButtonState._noAbierto();
  }

  @override
  State<PayButton> createState() => _GooglePayButtonState();
}

/// Un pago de Google Pay pedido y todavía sin respuesta. No depende del botón que lo abrió,
/// que puede desaparecer o recrearse con la hoja de Google abierta.
class _IntentoGooglePay {
  _IntentoGooglePay(GooglePayButton boton, this.iniciador)
      : paymentId = boton.paymentId,
        firma = boton._firma {
    _reloj;
  }

  final Object? paymentId;
  final String firma;
  final _GooglePayButtonState? iniciador;

  /// Con la hoja de Google abierta no se puede pulsar: una pulsación pasado este rato es que algo va mal.
  bool tarda = false;
  late final Timer _reloj = Timer(const Duration(seconds: 5), () => tarda = true);

  /// El botón que debe recibir la respuesta: el que abrió el pago o, si la pantalla lo ha recreado,
  /// el que lleva su mismo [paymentId]. Otro botón tramitaría un pago que no es el suyo.
  GooglePayButton? get destinatario => (iniciador?.mounted ?? false)
      ? iniciador!.widget as GooglePayButton
      : _GooglePayButtonState._delPago(paymentId);

  bool esElPagoDe(GooglePayButton boton) => boton.paymentId == paymentId && boton._firma == firma;
}

class _GooglePayButtonState extends _PayButtonState {
  static const eventChannel = EventChannel('plugins.flutter.io/pay/payment_result');
  // Una suscripción para todos los botones: con una por botón, al recrearlo en el mismo frame el cancel
  // del viejo llegaba después del listen del nuevo y cerraba el canal (Google Pay dejaba de abrirse).
  static StreamSubscription<Map<String, dynamic>>? _paymentResultSubscription;
  static final List<_GooglePayButtonState> _montados = [];

  // La vista nativa guarda el onPressed del widget con el que se creó, así que el estado se busca
  // por cualquiera de los widgets que ha tenido.
  static final Expando<_GooglePayButtonState> _estados = Expando();

  // Un pago cada vez: la respuesta de Google no dice de qué pago es. Solo lo cierra esa respuesta
  // (Android contesta siempre al cerrarse la hoja) o que la hoja no llegue a abrirse.
  static _IntentoGooglePay? _intento;

  static bool _iniciar(GooglePayButton boton) {
    final _IntentoGooglePay? pendiente = _intento;
    if (pendiente != null) {
      if (pendiente.tarda) boton._deliverError(PlatformException(code: 'paymentInProgress'));
      return false;
    }
    _intento = _IntentoGooglePay(boton, _estados[boton]);
    return true;
  }

  static _IntentoGooglePay? _cerrarIntento() {
    final _IntentoGooglePay? intento = _intento;
    intento?._reloj.cancel();
    _intento = null;
    return intento;
  }

  static void _noAbierto() {
    _cerrarIntento();
    _cerrarSiSobra();
  }

  static void _alResponder({Map<String, dynamic>? resultado, Object? error}) {
    final _IntentoGooglePay? intento = _cerrarIntento();
    final GooglePayButton? boton = intento?.destinatario;
    if (boton != null) {
      if (resultado == null) {
        boton._deliverError(error);
      } else if (intento!.esElPagoDe(boton)) {
        boton._deliverPaymentResult(resultado);
      } else {
        // El importe o el pago han cambiado con la hoja abierta: se avisa en vez de cobrar otra cosa
        boton._deliverError(PlatformException(code: 'paymentRequestChanged'));
      }
    }
    _cerrarSiSobra();
  }

  // El widget al día del botón pulsado o, si la pantalla lo ha recreado, el del mismo pago
  static GooglePayButton? _botonMontado(GooglePayButton boton) {
    final _GooglePayButtonState? estado = _estados[boton];
    if (estado == null) return boton;
    return estado.mounted ? estado.widget as GooglePayButton : _delPago(boton.paymentId);
  }

  static GooglePayButton? _delPago(Object? paymentId) {
    if (paymentId == null) return null;
    GooglePayButton? boton;
    for (final _GooglePayButtonState montado in _montados) {
      final GooglePayButton candidato = montado.widget as GooglePayButton;
      if (candidato.paymentId == paymentId) boton = candidato;
    }
    return boton;
  }

  // El canal sigue abierto mientras haya un botón o una respuesta por llegar
  static void _cerrarSiSobra() {
    if (_montados.isNotEmpty || _intento != null) return;
    _paymentResultSubscription?.cancel();
    _paymentResultSubscription = null;
  }

  @override
  void _preparePaymentResultStream() {
    if (kIsWeb) return;
    _estados[widget] = this;
    _montados.add(this);
    if (_paymentResultSubscription != null) return;
    _paymentResultSubscription = eventChannel
        .receiveBroadcastStream()
        .cast<String>()
        .map(jsonDecode)
        .cast<Map<String, dynamic>>()
        .listen(
          (result) => _alResponder(resultado: result),
          onError: (Object? error) => _alResponder(error: error),
        );
  }

  @override
  void didUpdateWidget(covariant PayButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!kIsWeb) _estados[widget] = this;
  }

  @override
  void dispose() {
    if (_montados.remove(this)) _cerrarSiSobra();
    super.dispose();
  }
}
