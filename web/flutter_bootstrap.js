{{flutter_js}}
{{flutter_build_config}}

{
  // The folder of this release's script and drawing engine, put in by
  // web/scripts/package_release.js.
  const release = '';
  _flutter.loader.load({
    config: { entrypointBaseUrl: release, canvasKitBaseUrl: release + 'canvaskit/' },
  });
}
