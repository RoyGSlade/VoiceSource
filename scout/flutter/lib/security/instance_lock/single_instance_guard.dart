import 'dart:io';

class SingleInstanceError implements IOException {
  SingleInstanceError(this.message);

  final String message;

  @override
  String toString() => message;
}

class SingleInstanceGuard {
  SingleInstanceGuard(this.lockPath);

  final String lockPath;
  RandomAccessFile? _lockFile;
  bool _acquired = false;

  bool get acquired => _acquired;

  Future<void> acquire() async {
    if (_acquired) {
      return;
    }
    final File file = File(lockPath);
    await file.parent.create(recursive: true);
    final RandomAccessFile opened =
        await file.open(mode: FileMode.writeOnlyAppend);
    try {
      await opened.lock(FileLock.exclusive);
      await opened.writeString('voicesource-scout-instance-lock\n');
      _lockFile = opened;
      _acquired = true;
    } catch (error) {
      await opened.close();
      throw SingleInstanceError(
        'Scout single-instance lock is already held at `$lockPath`: $error',
      );
    }
  }

  Future<void> release() async {
    if (!_acquired) {
      return;
    }
    final RandomAccessFile? file = _lockFile;
    _lockFile = null;
    _acquired = false;
    if (file == null) {
      return;
    }
    try {
      await file.unlock();
    } catch (_) {
      // Ignore unlock errors on shutdown path.
    }
    await file.close();
  }
}
