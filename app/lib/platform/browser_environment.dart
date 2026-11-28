export 'browser_environment_base.dart';
export 'browser_environment_stub.dart'
    if (dart.library.js_interop) 'browser_environment_web.dart';

