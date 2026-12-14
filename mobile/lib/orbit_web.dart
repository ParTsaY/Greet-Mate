import 'dart:js_interop';

@JS('greetMateOrbitBurst')
external JSFunction? get _burst;

void Function()? playWebOrbit(
  double x,
  double y,
  double width,
  double height,
  int color,
) {
  final stop = _burst?.callAsFunction(
    null,
    x.toJS,
    y.toJS,
    width.toJS,
    [height.toJS, color.toJS].toJS,
  );
  if (stop == null || !stop.isA<JSFunction>()) return null;
  return () => (stop as JSFunction).callAsFunction();
}
