import 'dart:ffi';

/// A process serial number, as GetProcessForPID fills it in.
final class _ProcessSerialNumber extends Struct {
  @Uint32()
  external int high;
  @Uint32()
  external int low;
}

/// Why [focusWindow] couldn't bring a window up.
enum FocusFailure {
  /// The terminal doesn't have Accessibility permission.
  notTrusted,

  /// macOS doesn't have the (private) calls this needs.
  unsupported,

  /// The window's Accessibility element couldn't be found.
  notFound,

  /// macOS refused to raise it.
  refused,
}

/// How many Accessibility element ids are tried when looking for a window:
/// a window is usually found within the first hundred, and the search takes
/// about a second per hundred thousand.
const _elementSearchLimit = 20000;

/// Brings the window numbered [windowId] (its window server number) of the
/// process [pid] to the front, switching to the desktop (Space) it is on,
/// the way window switchers do: through private macOS calls, as there is no
/// public way. Needs Accessibility permission. Returns null when it worked.
FocusFailure? focusWindow(int pid, int windowId) {
  try {
    return _Focus().focus(pid, windowId);
  } on ArgumentError {
    // A function this needs isn't there (a newer macOS).
    return FocusFailure.unsupported;
  } on Exception {
    return FocusFailure.unsupported;
  }
}

class _Focus {
  final _libc = DynamicLibrary.process();
  final _cf = DynamicLibrary.open('/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation');
  final _app = DynamicLibrary.open('/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices');
  final _sky = DynamicLibrary.open('/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight');

  late final _malloc = _libc.lookupFunction<Pointer<Void> Function(IntPtr), Pointer<Void> Function(int)>('malloc');
  late final _free = _libc.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('free');
  late final _cfRelease = _cf.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('CFRelease');
  late final _cfDataCreate = _cf.lookupFunction<Pointer<Void> Function(Pointer<Void>, Pointer<Uint8>, IntPtr),
      Pointer<Void> Function(Pointer<Void>, Pointer<Uint8>, int)>('CFDataCreate');
  late final _cfStringCreate = _cf.lookupFunction<Pointer<Void> Function(Pointer<Void>, Pointer<Uint8>, Uint32),
      Pointer<Void> Function(Pointer<Void>, Pointer<Uint8>, int)>('CFStringCreateWithCString');
  late final _isTrusted = _app.lookupFunction<Uint8 Function(), int Function()>('AXIsProcessTrusted');
  late final _createWithToken = _app.lookupFunction<Pointer<Void> Function(Pointer<Void>),
      Pointer<Void> Function(Pointer<Void>)>('_AXUIElementCreateWithRemoteToken');
  late final _getWindow = _app.lookupFunction<Int32 Function(Pointer<Void>, Pointer<Uint32>),
      int Function(Pointer<Void>, Pointer<Uint32>)>('_AXUIElementGetWindow');
  late final _performAction = _app.lookupFunction<Int32 Function(Pointer<Void>, Pointer<Void>),
      int Function(Pointer<Void>, Pointer<Void>)>('AXUIElementPerformAction');
  late final _getProcessForPid = _app.lookupFunction<Int32 Function(Int32, Pointer<_ProcessSerialNumber>),
      int Function(int, Pointer<_ProcessSerialNumber>)>('GetProcessForPID');
  late final _setFrontProcess = _sky.lookupFunction<Int32 Function(Pointer<_ProcessSerialNumber>, Uint32, Uint32),
      int Function(Pointer<_ProcessSerialNumber>, int, int)>('_SLPSSetFrontProcessWithOptions');
  late final _postEventRecord = _sky.lookupFunction<Int32 Function(Pointer<_ProcessSerialNumber>, Pointer<Uint8>),
      int Function(Pointer<_ProcessSerialNumber>, Pointer<Uint8>)>('SLPSPostEventRecordTo');

  Pointer<T> _alloc<T extends NativeType>(int bytes) {
    final pointer = _malloc(bytes).cast<Uint8>();
    for (var i = 0; i < bytes; i++) {
      pointer[i] = 0;
    }
    return pointer.cast<T>();
  }

  static void _put32(Pointer<Uint8> bytes, int at, int value) {
    for (var i = 0; i < 4; i++) {
      bytes[at + i] = (value >> (8 * i)) & 0xff;
    }
  }

  FocusFailure? focus(int pid, int windowId) {
    if (_isTrusted() == 0) return FocusFailure.notTrusted;
    final element = _findElement(pid, windowId);
    if (element == nullptr) return FocusFailure.notFound;
    final psn = _alloc<_ProcessSerialNumber>(sizeOf<_ProcessSerialNumber>());
    final event = _alloc<Uint8>(0xf8);
    final name = _alloc<Uint8>(16);
    try {
      if (_getProcessForPid(pid, psn) != 0) return FocusFailure.refused;
      // Make the app frontmost with this window (0x200: user generated).
      if (_setFrontProcess(psn, windowId, 0x200) != 0) return FocusFailure.refused;
      // Make the window key: the event record window switchers send.
      event[0x04] = 0xf8;
      event[0x3a] = 0x10;
      _put32(event, 0x3c, windowId);
      for (var i = 0; i < 0x10; i++) {
        event[0x20 + i] = 0xff;
      }
      event[0x08] = 0x01;
      _postEventRecord(psn, event);
      event[0x08] = 0x02;
      _postEventRecord(psn, event);
      // Raising it is what moves to its desktop.
      const action = 'AXRaise';
      for (var i = 0; i < action.length; i++) {
        name[i] = action.codeUnitAt(i);
      }
      final actionName = _cfStringCreate(nullptr, name, 0x08000100); // UTF-8
      final result = _performAction(element, actionName);
      _cfRelease(actionName);
      return result == 0 ? null : FocusFailure.refused;
    } finally {
      _cfRelease(element);
      _free(psn.cast());
      _free(event.cast());
      _free(name.cast());
    }
  }

  /// The Accessibility element of [windowId], which macOS only lists for
  /// windows on the current desktop, so it is found by trying element ids
  /// in a remote token (pid, 0, 'coco', element id) until one is the window.
  Pointer<Void> _findElement(int pid, int windowId) {
    final token = _alloc<Uint8>(20);
    final found = _alloc<Uint32>(4);
    try {
      _put32(token, 0, pid);
      _put32(token, 8, 0x636f636f);
      for (var id = 0; id < _elementSearchLimit; id++) {
        _put32(token, 12, id);
        final data = _cfDataCreate(nullptr, token, 20);
        final element = _createWithToken(data);
        _cfRelease(data);
        if (element == nullptr) continue;
        if (_getWindow(element, found) == 0 && found.value == windowId) return element;
        _cfRelease(element);
      }
      return nullptr;
    } finally {
      _free(token.cast());
      _free(found.cast());
    }
  }
}
