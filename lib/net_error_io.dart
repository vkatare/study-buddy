import 'dart:io';

/// Returns true when [error] is a native [SocketException] (DNS, offline, etc.).
bool isPlatformSocketException(Object error) => error is SocketException;
