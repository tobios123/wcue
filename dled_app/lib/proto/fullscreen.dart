// fullscreen.dart -- the web app over the whole screen, without the browser's
// tabs and address bar: a press on the logo turns it on and off. Null where
// there is nothing to turn on: the Windows and Android apps, and a browser
// that can't (Safari on an iPhone).

export 'fullscreen_stub.dart' if (dart.library.js_interop) 'fullscreen_web.dart';
