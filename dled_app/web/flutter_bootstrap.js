{{flutter_js}}
{{flutter_build_config}}
// DLED: a venue often has no internet, so CanvasKit comes from where the
// page comes from (the DLED Box), and always the "full" variant: the box
// keeps only that one (firmware/dled_box/tools/build_www.py).
_flutter.loader.load({
  config: { canvasKitVariant: "full", canvasKitBaseUrl: "canvaskit/" },
});
