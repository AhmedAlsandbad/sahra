import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../data/accounts.dart';

/// Passwords in the OS secure store: Keychain (macOS / iOS), Credential
/// Manager (Windows), Keystore-backed encrypted prefs (Android).
///
/// If the store is unavailable (e.g. an ad-hoc signed macOS build without a
/// keychain access group), AccountStore falls back to the app database and
/// logs it, so the app keeps working.
class SecureSecretStore implements SecretStore {
  const SecureSecretStore();

  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
    // macOS: use the classic login keychain. The data-protection keychain
    // (plugin default) needs a keychain-access-groups entitlement, which an
    // ad-hoc signed build can't carry, and fails with -34018.
    mOptions: MacOsOptions(useDataProtectionKeyChain: false),
  );

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) => _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}
