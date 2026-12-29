// The browser's Fullscreen API. It works over plain http (the box's page),
// but only right after a press or a key: call it from the tap itself.

import 'dart:js_interop';

@JS()
external Doc get document;

extension type Doc._(JSObject _) implements JSObject {
  external bool? get fullscreenEnabled;
  external JSObject? get fullscreenElement;
  external Elem? get documentElement;
  external JSPromise<JSAny?> exitFullscreen();
}

extension type Elem._(JSObject _) implements JSObject {
  external JSPromise<JSAny?> requestFullscreen();
}

void Function()? get toggleFullscreen => document.fullscreenEnabled == true ? _toggle : null;

Future<void> _toggle() async {
  try {
    if (document.fullscreenElement != null) {
      await document.exitFullscreen().toDart;
    } else {
      await document.documentElement?.requestFullscreen().toDart;
    }
  } catch (_) {
    // the browser said no: the page stays as it is
  }
}
