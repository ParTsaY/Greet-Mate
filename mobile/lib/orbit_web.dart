import 'dart:js_interop';

@JS('greetMateOrbitBurst')
external JSFunction? get _burst;

void Function()? playWebOrbit(double x, double y, double width, double height) {
  final stop = _burst?.callAsFunction(
    null,
    x.toJS,
    y.toJS,
    width.toJS,
    height.toJS,
  );
  if (stop == null || !stop.isA<JSFunction>()) return null;
  return () => (stop as JSFunction).callAsFunction();
}
