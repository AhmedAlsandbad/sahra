import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/db.dart';
import 'package:sahra/data/accounts.dart';
import 'package:sahra/data/catalog_repo.dart';
import 'package:sahra/data/models.dart';

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('sahra-accounts-'));
  tearDown(() async => dir.delete(recursive: true));

  const legacy = Account(server: 'http://panel.example:8080', username: 'ahmed', password: 's3cret');

  test('migrates a single-account install into playlist #1 without data loss', () async {
    final old = Db.open('${dir.path}/sahra.db');
    old.setKv('account', legacy.encode());
    old.setKv('locale', 'en');
    old.setKv('theme', 'red');
    old.setKv('auto_skip_intro', '1');
    CatalogRepo(old).toggleFavorite(MediaKind.live, 42);
    old.raw.dispose();

    final secrets = MemorySecretStore();
    final store = await AccountStore.open(dir.path, secrets);
    expect(store.accounts, hasLength(1));
    final a = store.accounts.single;
    expect(store.activeId, a.id);
    expect(a.name, 'panel.example');
    expect(a.username, 'ahmed');
    expect(secrets.values.values, ['s3cret']);
    expect(store.global.getKv('locale'), 'en');
    expect(store.global.getKv('theme'), 'red');
    expect(File('${dir.path}/sahra.db').existsSync(), isFalse);

    final moved = Db.open(store.dbPath(a.id));
    expect(moved.getKv('account'), isNull, reason: 'plaintext password wiped');
    expect(moved.getKv('auto_skip_intro'), '1');
    expect(CatalogRepo(moved).favoriteIds(MediaKind.live), {42});
    moved.raw.dispose();

    final creds = await store.credentials(a.id);
    expect(creds?.password, 's3cret');
    expect(creds?.server, legacy.server);
    store.global.raw.dispose();

    // Re-opening does not migrate again.
    final again = await AccountStore.open(dir.path, secrets);
    expect(again.accounts.map((e) => e.id), [a.id]);
    again.global.raw.dispose();
  });

  test('never saves a password as plain text when secure storage fails', () async {
    final secrets = MemorySecretStore()..failing = true;
    final logs = <String>[];
    final store = await AccountStore.open(dir.path, secrets, log: logs.add);
    await expectLater(store.add(legacy, name: 'Home'), throwsA(isA<SecureStoreUnavailable>()));
    expect(store.accounts, isEmpty, reason: 'nothing saved when the person has not agreed');
    expect(logs, isNotEmpty);

    final a = await store.add(legacy, name: 'Home', allowUnsaved: true);
    expect(store.isUnsaved(a.id), isTrue);
    expect((await store.credentials(a.id))?.password, 's3cret');
    final rows = store.global.raw.select("SELECT v FROM kv WHERE v LIKE '%s3cret%'");
    expect(rows, isEmpty, reason: 'the password must not reach the database');
    store.global.raw.dispose();

    // Next launch: the playlist is listed but its password is gone.
    final again = await AccountStore.open(dir.path, secrets);
    expect(again.byId(a.id), isNotNull);
    expect(await again.credentials(a.id), isNull);
    expect(again.find('http://panel.example:8080/', 'ahmed')?.id, a.id);
    again.global.raw.dispose();
  });

  test('a plain-text password from an older build moves into the secure store', () async {
    final secrets = MemorySecretStore();
    final store = await AccountStore.open(dir.path, secrets);
    final a = await store.add(legacy, name: 'Home');
    await secrets.delete('sahra.account.${a.id}.password');
    store.global.setKv('pw:${a.id}', 'old-plain');
    expect((await store.credentials(a.id))?.password, 'old-plain');
    expect(store.global.getKv('pw:${a.id}'), isNull);
    expect(await secrets.read('sahra.account.${a.id}.password'), 'old-plain');
    store.global.raw.dispose();
  });

  test('playlists are isolated and removal deletes their data', () async {
    final secrets = MemorySecretStore();
    final store = await AccountStore.open(dir.path, secrets);
    final a = await store.add(legacy, name: 'Home');
    final b = await store.add(const Account(server: 'other.tv', username: 'x', password: 'y'));
    expect(b.name, 'other.tv');
    expect(a.initials, 'HO');
    expect(const AccountInfo(id: 'x', name: 'البيت — Home', server: '', username: '').initials, 'اH');
    expect(const AccountInfo(id: 'x', name: '—', server: '', username: '').initials, '?');

    final dbA = Db.open(store.dbPath(a.id));
    CatalogRepo(dbA).toggleFavorite(MediaKind.movie, 7);
    final dbB = Db.open(store.dbPath(b.id));
    expect(CatalogRepo(dbB).favoriteIds(MediaKind.movie), isEmpty);
    expect(CatalogRepo(dbA).favoriteIds(MediaKind.movie), {7});
    dbA.raw.dispose();
    dbB.raw.dispose();

    await store.update(a.copyWith(name: 'Living room'));
    expect(store.byId(a.id)?.name, 'Living room');

    store.activeId = a.id;
    await store.remove(a.id);
    expect(store.accounts.map((e) => e.id), [b.id]);
    expect(store.activeId, isNull);
    expect(await store.credentials(a.id), isNull);
    expect(File(store.dbPath(a.id)).existsSync(), isFalse);
    expect(secrets.values.length, 1);
    store.global.raw.dispose();
  });
}
