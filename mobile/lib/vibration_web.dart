import 'dart:js_interop';

@JS('navigator.vibrate')
external JSFunction? get _vibrate;
@JS('navigator')
external JSObject get _navigator;

bool webPulse(bool match) {
  _vibrate?.callAsFunction(_navigator, (match ? [35, 75, 60] : [12]).jsify());
  return true;
}

bool get supportsPulse => _vibrate != null;
