import 'package:flutter/services.dart';

import '../utils/apex_logger.dart';

const _channel = MethodChannel('com.apex.core/window');

/// Brings the app's window to the front after the user pressed its notice.
Future<void> presentWindow() async {
  try {
    await _channel.invokeMethod<void>('present');
  } on PlatformException catch (e) {
    ApexLogger.instance.log('NOTICE', 'The window did not come to the front: $e', LogLevel.warning);
  } on MissingPluginException catch (e) {
    ApexLogger.instance.log('NOTICE', 'The window did not come to the front: $e', LogLevel.warning);
  }
}
