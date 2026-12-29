{{flutter_js}}
{{flutter_build_config}}
// WCUE LED: a venue often has no internet, so CanvasKit comes from where the
// page comes from (the WCUE LED Box), and always the "full" variant: the box
// keeps only that one (firmware/wcue_box/tools/build_www.py).
_flutter.loader.load({
  config: { canvasKitVariant: "full", canvasKitBaseUrl: "canvaskit/" },
});
