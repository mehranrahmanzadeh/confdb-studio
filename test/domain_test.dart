import 'dart:convert';
import 'dart:io';

import 'package:confdb_studio/data/fake/fake_repository.dart';
import 'package:confdb_studio/data/fake/sample_data.dart';
import 'package:confdb_studio/data/models.dart';
import 'package:confdb_studio/domain/access.dart';
import 'package:confdb_studio/domain/analysis.dart';
import 'package:confdb_studio/domain/attention.dart';
import 'package:confdb_studio/domain/drafts.dart';
import 'package:confdb_studio/domain/store_sync.dart';
import 'package:confdb_studio/data/remote/remote_models.dart';
import 'package:confdb_studio/domain/remote.dart' show MessageStatus, RemoteAction, RemoteResponse;
import 'package:confdb_studio/domain/playground.dart';
import 'package:confdb_studio/domain/schema_codec.dart';
import 'package:confdb_studio/domain/values.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('schema codec', () {
    test('imports an assertion preview without body-length with its storage and aliases', () {
      final draft = networkRev4.copyWith(
        aliases: {'label': const StorageNode(key: 'label', kind: StorageKind.string)},
      );
      final text = formatAssertionPreview(draft);
      for (final suffix in ['', '\n\nSIGNATURE\n']) {
        final imported = parseSchemaFile('$text$suffix');
        expect(encodeStorage(imported.storage, aliases: imported.aliases), encodeStorage(draft.storage, aliases: draft.aliases));
        expect(encodeViews(imported.views), encodeViews(draft.views));
        expect(lintSchema(imported).where((issue) => issue.isError), isEmpty);
      }
    });

    test('a formatted signed assertion reads back with its body-length', () {
      final text = formatSignedAssertion(
        networkRev4.copyWith(summary: 'Wi-Fi: café'),
        timestamp: DateTime.utc(2026, 10, 5),
        signKey: 'KEY',
        signature: 'SIG',
      );
      final parsed = parseSchemaFile(text);
      expect(parsed.summary, 'Wi-Fi: café');
      expect(encodeViews(parsed.views), encodeViews(networkRev4.views));
      expect(encodeStorage(parsed.storage), encodeStorage(networkRev4.storage));
      expect(text, endsWith('\n\nSIG'));
    });

    test('reads assertion body-length as UTF-8 bytes, not characters', () {
      final body = '{"storage":{"schema":{"label":{"type":"string","choices":["caf\u00e9"]}}}}';
      final text =
          'type: confdb-schema\naccount-id: acme\nname: labels\n'
          'body-length: ${utf8.encode(body).length}\n\n$body\n\nSIGNATURE';
      final imported = parseSchemaFile(text);
      expect(imported.storage.lookup('label')!.choices, ['caf\u00e9']);
    });

    test('rejects invalid lengths, truncated bodies and malformed unsigned storage', () {
      const headers = 'type: confdb-schema\naccount-id: acme\nname: broken\n';
      for (final text in [
        '${headers}body-length: nope\n\n{}',
        '${headers}body-length: -1\n\n{}',
        '${headers}body-length: 100\n\n{}',
        '${headers}body-length: 100',
        '$headers\n{"storage":',
      ]) {
        expect(() => parseSchemaFile(text), throwsA(isA<SchemaFormatException>()), reason: text);
      }
    });

    test('decodes a real confdb-schema assertion from snapd', () {
      final a = jsonDecode(File('test/fixtures/validation_sets_assertion.json').readAsStringSync()) as Map;
      final s = schemaFromHeaders(a['headers'] as Map, jsonDecode(a['body'] as String));
      expect(s.id.path, 'system/validation-sets');
      expect(s.builtIn, isTrue);
      expect(s.views.map((v) => v.name), ['admin', 'pinning-admin', 'state']);
      // A simple `content` (plain, non-array `storage` subkeys, or a nested
      // array element with its own `content` like `snaps[{n}]`) collapses
      // into one rule with that tree; only a differing `request`/`access`
      // forces a fall back to flattening into leaf rules (not exercised by
      // this fixture's `admin` view, which collapses fully).
      final admin = s.view('admin')!;
      expect(admin.rules, hasLength(2));
      expect(admin.rules[0].request, '{account}.{set-name}');
      expect(admin.rules[0].storage, 'v1.{account}.{set-name}');
      expect(admin.rules[0].access, RuleAccess.write);
      expect(admin.rules[0].content, [const ContentField(key: 'pinned-sequence'), const ContentField(key: 'mode')]);
      expect(admin.rules[1].request, '{account}.{set-name}');
      expect(admin.rules[1].storage, 'v1.{account}.{set-name}');
      expect(admin.rules[1].access, RuleAccess.read);
      expect(admin.rules[1].content, [
        const ContentField(
          key: 'snaps[{n}]',
          children: [
            ContentField(key: 'name'),
            ContentField(key: 'id'),
            ContentField(key: 'revision'),
            ContentField(key: 'presence'),
          ],
        ),
        const ContentField(key: 'status'),
        const ContentField(key: 'sequence'),
        const ContentField(key: 'revision'),
        const ContentField(key: 'pinned-sequence'),
        const ContentField(key: 'mode'),
      ]);
      expect(s.storage.lookup('v1'), isNotNull);
    });

    test('a rule\'s "content" subset round-trips to and from JSON', () {
      final views = decodeViews({
        'actuator-admin': {
          'rules': [
            {
              'request': 'actuators.{act}',
              'storage': 'actuators.{act}',
              'access': 'read-write',
              'content': [
                {'storage': 'mode'},
                {'storage': 'manual-speed'},
              ],
            },
          ],
        },
      });
      final rule = views.single.rules.single;
      expect(rule.request, 'actuators.{act}');
      expect(rule.storage, 'actuators.{act}');
      expect(rule.content, [const ContentField(key: 'mode'), const ContentField(key: 'manual-speed')]);

      final encoded = encodeViews(views);
      expect((encoded['actuator-admin'] as Map)['rules'], [
        {
          'request': 'actuators.{act}',
          'storage': 'actuators.{act}',
          'access': 'read-write',
          'content': [
            {'storage': 'mode'},
            {'storage': 'manual-speed'},
          ],
        },
      ]);
    });

    test('a rule\'s nested "content" (a subset of a subset) round-trips to and from JSON', () {
      final views = decodeViews({
        'actuator-admin': {
          'rules': [
            {
              'request': 'actuators.{act}',
              'storage': 'actuators.{act}',
              'access': 'read-write',
              'content': [
                {
                  'storage': 'limits',
                  'content': [
                    {'storage': 'min'},
                    {'storage': 'max'},
                  ],
                },
                {'storage': 'mode'},
              ],
            },
          ],
        },
      });
      final rule = views.single.rules.single;
      expect(rule.content, [
        const ContentField(
          key: 'limits',
          children: [
            ContentField(key: 'min'),
            ContentField(key: 'max'),
          ],
        ),
        const ContentField(key: 'mode'),
      ]);

      final encoded = encodeViews(views);
      expect((encoded['actuator-admin'] as Map)['rules'], [
        {
          'request': 'actuators.{act}',
          'storage': 'actuators.{act}',
          'access': 'read-write',
          'content': [
            {
              'storage': 'limits',
              'content': [
                {'storage': 'min'},
                {'storage': 'max'},
              ],
            },
            {'storage': 'mode'},
          ],
        },
      ]);

      // Decoding the re-encoded JSON gives back the same subset.
      expect(decodeViews(encoded).single.rules.single.content, rule.content);
    });

    test('round-trips the sample storage schema', () {
      final json = jsonDecode(prettyStorageJson(networkRev4.storage));
      final back = decodeStorage(json).storage;
      expect(
        back.leaves().map((l) => '${l.$1}:${describeLeaf(l.$2)}'),
        networkRev4.storage.leaves().map((l) => '${l.$1}:${describeLeaf(l.$2)}'),
      );
    });

    test('rejects malformed storage with a readable message', () {
      expect(() => decodeStorage({'storage': {}}), throwsA(isA<SchemaFormatException>()));
      expect(
        () => decodeStorage({
          'schema': {'a': '\${nope}'},
        }),
        throwsA(isA<SchemaFormatException>()),
      );
    });

    test('secret visibility round-trips', () {
      final root = decodeStorage({
        'schema': {
          'psk': {'type': 'string', 'visibility': 'secret'},
          'ssid': 'string',
        },
      }).storage;
      expect(root.lookup('psk')!.secret, isTrue);
      expect(root.lookup('ssid')!.secret, isFalse);
      final json = encodeStorage(root);
      expect(((json['storage'] as Map)['schema'] as Map)['psk'], {'type': 'string', 'visibility': 'secret'});
      expect(decodeStorage(json).storage.lookup('psk')!.secret, isTrue);
    });

    test('rejects secrets inside alias types', () {
      expect(
        () => decodeStorage({
          'aliases': {
            'creds': {
              'type': 'map',
              'schema': {
                'password': {'type': 'string', 'visibility': 'secret'},
              },
            },
          },
          'schema': {'login': '\${creds}'},
        }),
        throwsA(isA<SchemaFormatException>().having((e) => e.toString(), 'message', contains('alias'))),
      );
    });

    test('a map\'s "required" key combinations round-trip, both flat and alternative forms', () {
      final flat = decodeStorage({
        'schema': {
          'release': {
            'type': 'map',
            'schema': {'name': 'string', 'revision': 'int', 'version': 'string'},
            'required': ['name', 'revision'],
          },
        },
      }).storage;
      expect(flat.lookup('release')!.required, [
        ['name', 'revision'],
      ]);
      final flatJson = encodeStorage(flat);
      expect(((flatJson['storage'] as Map)['schema'] as Map)['release'], {
        'schema': {'name': 'string', 'revision': 'int', 'version': 'string'},
        'required': ['name', 'revision'],
      });

      final alt = decodeStorage({
        'schema': {
          'release': {
            'type': 'map',
            'schema': {'name': 'string', 'id': 'string'},
            'required': [
              ['name'],
              ['id'],
            ],
          },
        },
      }).storage;
      expect(alt.lookup('release')!.required, [
        ['name'],
        ['id'],
      ]);
      expect(decodeStorage(encodeStorage(alt)).storage.lookup('release')!.required, alt.lookup('release')!.required);
    });

    test('"required" rejects an unknown key and a "keys"/"values" map', () {
      expect(
        () => decodeStorage({
          'schema': {
            'release': {
              'type': 'map',
              'schema': {'name': 'string'},
              'required': ['nope'],
            },
          },
        }),
        throwsA(isA<SchemaFormatException>()),
      );
      expect(
        () => decodeStorage({
          'schema': {
            'release': {
              'type': 'map',
              'values': 'string',
              'required': ['name'],
            },
          },
        }),
        throwsA(isA<SchemaFormatException>()),
      );
    });

    test('an "int" with "choices" round-trips as numbers, not strings', () {
      final s = decodeStorage({
        'schema': {
          'sample-rate': {
            'type': 'int',
            'choices': [100, 500, 800],
          },
        },
      });
      final node = s.storage.lookup('sample-rate')!;
      expect(node.kind, StorageKind.int);
      expect(node.choices, ['100', '500', '800']);
      final encoded = (encodeStorage(s.storage)['storage'] as Map)['schema'] as Map;
      expect(encoded['sample-rate'], {
        'type': 'int',
        'choices': [100, 500, 800],
      });
    });

    test('"choices" rejects a "pattern" on the same string, and "min"/"max" on the same int', () {
      expect(
        () => decodeStorage({
          'schema': {
            'band': {
              'type': 'string',
              'choices': ['2.4GHz', '5GHz'],
              'pattern': r'^.*GHz$',
            },
          },
        }),
        throwsA(isA<SchemaFormatException>()),
      );
      expect(
        () => decodeStorage({
          'schema': {
            'rate': {
              'type': 'int',
              'choices': [100, 500],
              'min': 0,
            },
          },
        }),
        throwsA(isA<SchemaFormatException>()),
      );
    });

    test('an array\'s "unique" round-trips', () {
      final s = decodeStorage({
        'schema': {
          'tags': {'type': 'array', 'values': 'string', 'unique': true},
        },
      });
      final node = s.storage.lookup('tags')!;
      expect(node.unique, isTrue);
      expect(node.constraintSummary, 'unique');
      final encoded = (encodeStorage(s.storage)['storage'] as Map)['schema'] as Map;
      expect(encoded['tags'], {'type': 'array', 'values': 'string', 'unique': true});
    });

    test('an array of maps round-trips, with the element reachable at `[{n}]`', () {
      final s = decodeStorage({
        'schema': {
          'devices': {
            'type': 'array',
            'values': {
              'schema': {'name': 'string', 'id': 'int'},
            },
          },
        },
      });
      final devices = s.storage.lookup('devices')!;
      expect(devices.hasMapElement, isTrue);
      expect(s.storage.lookup('devices[{n}]')!.isMap, isTrue);
      expect(s.storage.lookup('devices[{n}].name')!.kind, StorageKind.string);
      expect(s.storage.leaves().map((l) => l.$1), containsAll(['devices[{n}].name', 'devices[{n}].id']));
      final encoded = (encodeStorage(s.storage)['storage'] as Map)['schema'] as Map;
      expect(encoded['devices'], {
        'type': 'array',
        'values': {
          'schema': {'name': 'string', 'id': 'int'},
        },
      });
    });

    test('an array of an alias\'s type round-trips', () {
      final s = decodeStorage({
        'aliases': {
          'port': {'type': 'int', 'min': 1, 'max': 65535},
        },
        'schema': {
          'ports': {'type': 'array', 'values': r'${port}'},
        },
      });
      final element = s.storage.lookup('ports')!.element!;
      expect(element.aliasRef, 'port');
      final encoded = (encodeStorage(s.storage)['storage'] as Map)['schema'] as Map;
      expect(encoded['ports'], {'type': 'array', 'values': r'${port}'});
    });

    test('setting an array\'s element to an alias via withElement keeps the reference', () {
      // Mirrors what storage_node_dialog.dart does when "elements use an
      // alias" is picked: build an alias-ref node and attach it with
      // withElement, rather than decoding it from JSON directly.
      final s = decodeStorage({
        'aliases': {
          'band': {
            'type': 'string',
            'choices': ['2.4', '5'],
          },
        },
        'schema': {
          'maps': {'type': 'array', 'values': 'string'},
        },
      });
      final alias = s.aliases['band']!;
      final array = s.storage.lookup('maps')!;
      final updated = array.withElement(alias.asAliasRef(StorageNode.placeholderKey, 'band'));
      expect(updated.element?.aliasRef, 'band');
      expect(updated.typeLabel, 'array<band>');
      final newStorage = s.storage.insert('maps', updated);
      final encoded = (encodeStorage(newStorage)['storage'] as Map)['schema'] as Map;
      expect(encoded['maps'], {'type': 'array', 'values': r'${band}'});
    });

    test('alternatives must agree on visibility', () {
      expect(
        () => decodeStorage({
          'schema': {
            'token': [
              {'type': 'string', 'visibility': 'secret'},
              'int',
            ],
          },
        }),
        throwsA(isA<SchemaFormatException>()),
      );
      final ok = decodeStorage({
        'schema': {
          'token': [
            {'type': 'string', 'visibility': 'secret'},
            {'type': 'int', 'visibility': 'secret'},
          ],
        },
      }).storage;
      expect(ok.lookup('token')!.secret, isTrue);
      expect(ok.lookup('token')!.alternatives, ['string', 'int']);
    });

    test('parses assertion text with YAML-style headers', () {
      final body = jsonEncode(encodeStorage(networkRev4.storage));
      final text =
          'type: confdb-schema\n'
          'authority-id: acme\n'
          'account-id: acme\n'
          'name: network\n'
          'revision: 4\n'
          'views:\n'
          '  wifi-admin:\n'
          '    rules:\n'
          '      -\n'
          '        request: ssid\n'
          '        storage: wifi.ssid\n'
          '        access: read-write\n'
          'body-length: ${body.length}\n'
          'sign-key-sha3-384: abc\n'
          '\n'
          '$body\n'
          '\n'
          'SIGNATURE';
      final s = parseAssertion(text);
      expect(s.id.path, 'acme/network');
      expect(s.revision, 4);
      expect(s.view('wifi-admin')!.rules.single.storage, 'wifi.ssid');
      expect(s.storage.lookup('wifi.band')!.choices, ['2.4GHz', '5GHz', 'auto']);
    });
  });

  group('lint and diff', () {
    test('a new schema preview reports its contents as additions', () {
      final diff = diffSchemas(null, networkRev4);

      expect(diff, isNotEmpty);
      expect(diff.every((line) => line.added), isTrue);
      expect(diff.any((line) => line.where == 'storage' && line.what.startsWith('wifi.ssid')), isTrue);
      expect(diff.any((line) => line.where == 'wifi-admin'), isTrue);
    });

    test('draft rev 5 has the wifi.signal error and the proxy.https warning', () {
      final issues = lintSchema(networkDraft);
      expect(issues.where((i) => i.isError).single.storagePath, 'wifi.signal');
      expect(issues.where((i) => !i.isError).single.storagePath, 'proxy.https');
    });

    test('the quick fix suggests an ephemeral int and clears the error', () {
      final issue = lintSchema(networkDraft).firstWhere((i) => i.isError);
      expect(describeLeaf(issue.suggestedLeaf!), 'int, ephemeral');
      final fixed = networkDraft.copyWith(storage: networkDraft.storage.insert('wifi.signal', issue.suggestedLeaf!));
      expect(lintSchema(fixed).where((i) => i.isError), isEmpty);

      final diff = diffSchemas(networkRev4, fixed);
      expect(diff.where((d) => d.added).length, 3);
      expect(diff.where((d) => !d.added).single.what, 'band → wifi.band  ·  read-write');
    });

    test('the same request path can repeat with non-overlapping access (read + write)', () {
      final schema = networkRev4.copyWith(
        views: [
          const ViewDef(
            name: 'wifi-split',
            rules: [
              ViewRule(request: 'ssid', storage: 'wifi.ssid', access: RuleAccess.read),
              ViewRule(request: 'ssid', storage: 'wifi.ssid', access: RuleAccess.write),
            ],
          ),
        ],
      );
      expect(lintSchema(schema).where((i) => i.isError), isEmpty);
    });

    test('the same request path twice with overlapping access is an error', () {
      final schema = networkRev4.copyWith(
        views: [
          const ViewDef(
            name: 'wifi-split',
            rules: [
              ViewRule(request: 'ssid', storage: 'wifi.ssid', access: RuleAccess.read),
              ViewRule(request: 'ssid', storage: 'wifi.ssid', access: RuleAccess.read),
            ],
          ),
        ],
      );
      final issue = lintSchema(schema).where((i) => i.isError).single;
      expect(issue.message, contains('used by more than one rule with overlapping access'));
    });

    test('read-write overlaps with any other access on the same request path', () {
      final schema = networkRev4.copyWith(
        views: [
          const ViewDef(
            name: 'wifi-split',
            rules: [
              ViewRule(request: 'ssid', storage: 'wifi.ssid', access: RuleAccess.readWrite),
              ViewRule(request: 'ssid', storage: 'wifi.ssid', access: RuleAccess.write),
            ],
          ),
        ],
      );
      final issue = lintSchema(schema).where((i) => i.isError).single;
      expect(issue.message, contains('used by more than one rule with overlapping access'));
    });
  });

  group('access', () {
    test('write to wifi.band runs custodian hooks, then the observer', () {
      final hooks = planWriteHooks(networkRev4, seedSnaps(), {'wifi.band', 'wifi.ssid'});
      expect(hooks.map((h) => '${h.snap} ${h.hook}'), [
        'net-manager change-view-wifi-admin',
        'net-manager save-view-wifi-admin',
        'wifi-indicator observe-view-wifi-state',
      ]);
    });

    test('browser-proxy stops at step 1 until its plug is connected', () async {
      final snap = seedSnaps().firstWhere((s) => s.name == 'browser-proxy');
      final d = await diagnoseAccess(
        snap: snap,
        storagePath: 'proxy.http',
        schemas: [networkRev4],
        readView: (_) => throw UnimplementedError(),
      );
      expect(d.failedStep, 1);
      expect(d.checks.first.fixConnect?.id, 'browser-proxy:proxy-state');

      final connected = snap.copyWith(plugs: [snap.plugs.single.copyWith(state: ConnState.connected)]);
      final ok = await diagnoseAccess(
        snap: connected,
        storagePath: 'proxy.http',
        schemas: [networkRev4],
        readView: (_) => throw UnimplementedError(),
      );
      expect(ok.ok, isTrue);
    });

    test('playground: net-manager is allowed, browser-proxy has no plug for the view', () {
      final snaps = seedSnaps();
      SimResult run(String snap) => simulate(
        SimRequest(draft: networkDraft, view: 'wifi-admin', path: 'ssid', isSet: false, snap: snaps.firstWhere((s) => s.name == snap)),
        snaps: snaps,
      );
      final ok = run('net-manager');
      expect(ok.allowed, isTrue);
      expect(ok.hasWarnings, isFalse);
      expect(ok.steps.map((s) => s.title), ['Plug', 'Custodian and hooks', 'Rule match', 'Storage and visibility']);
      expect(run('browser-proxy').deniedAt, 1);
    });
  });

  group('values', () {
    test('validates enums, ranges and hints', () {
      const band = StorageNode(key: 'band', kind: StorageKind.string, choices: ['2.4GHz', '5GHz', 'auto']);
      expect(validateValue(band, '5GHz'), isNull);
      expect(validateValue(band, '6GHz'), contains('one of'));
      expect(validateValue(const StorageNode(key: 'n', kind: StorageKind.int, min: 0, max: 100), '101'), contains('at most'));
      expect(
        validateValue(
          const StorageNode(key: 'psk', kind: StorageKind.string),
          'abc',
          hint: valueHints['wifi.psk'],
        ),
        contains('at least 8'),
      );
    });

    test('validates an "int" restricted to fixed choices', () {
      const rate = StorageNode(key: 'sample-rate', kind: StorageKind.int, choices: ['100', '500', '800']);
      expect(validateValue(rate, '500'), isNull);
      expect(validateValue(rate, '250'), contains('one of'));
    });

    test('builds snap set commands, masking secrets', () {
      const ref = ViewRef('acme', 'network', 'wifi-admin');
      expect(
        snapSetCommand(ref, [('band', '5GHz', false), ('ssid', 'acme-office-5g', false)]),
        'sudo snap set acme/network/wifi-admin band=5GHz ssid=acme-office-5g',
      );
      expect(snapSetCommand(ref, [('psk', 'secret', true)]), 'sudo snap set acme/network/wifi-admin psk=<value>');
    });
  });

  group('fake repository', () {
    test('net-manager rejects a short psk and nothing changes', () async {
      final repo = FakeConfdbRepository(scenario: const FakeScenario(latency: Duration.zero));
      const ref = ViewRef(acmeAccountId, 'network', 'wifi-admin');
      final rejected = await repo.applyValues(ref, {'psk': 'abc', 'band': '5GHz'});
      expect(rejected.status, ChangeStatus.error);
      expect(rejected.rejectedBy, 'net-manager');
      final band = (await repo.readView(ref)).entries.firstWhere((e) => e.key == 'band');
      expect(band.value, 'auto');

      final done = await repo.applyValues(ref, {'band': '5GHz'});
      expect(done.status, ChangeStatus.done);
      expect(done.id, rejected.id + 1);
      expect((await repo.readView(ref)).entries.firstWhere((e) => e.key == 'band').value, '5GHz');

      // Both are in the change history, newest first, the rejection still marked as one.
      final changes = await repo.listChanges();
      expect(changes.take(2).map((c) => c.id), [done.id, rejected.id]);
      expect(changes[1].status, ChangeStatus.error);
      expect(changes[1].rejectedBy, 'net-manager');
    });

    test('write-only values are never read back', () async {
      final repo = FakeConfdbRepository(scenario: const FakeScenario(latency: Duration.zero));
      final psk = (await repo.readView(const ViewRef(acmeAccountId, 'network', 'wifi-admin'))).entries.firstWhere((e) => e.key == 'psk');
      expect(psk.hasValue, isTrue);
      expect(psk.value, isNull);
    });

    test('secret values are left out of reads', () async {
      final repo = FakeConfdbRepository(scenario: const FakeScenario(latency: Duration.zero));
      final snapshot = await repo.readView(const ViewRef(acmeAccountId, 'network', 'wifi-admin'));
      final psk = snapshot.entries.firstWhere((e) => e.key == 'psk');
      expect(psk.secret, isTrue);
      expect(psk.masked, isTrue);
      expect(psk.value, isNull);
    });
  });

  group('attention', () {
    final now = DateTime(2026, 11, 29, 12);
    RemoteRequest request({required DateTime created, Map<String, RemoteResponse> responses = const {}}) => RemoteRequest(
      messageId: 'm1',
      action: RemoteAction.get,
      view: 'acme/network/wifi-admin',
      devices: const ['GW-1.gw.acme', 'GW-2.gw.acme'],
      created: created,
      validUntil: created.add(const Duration(hours: 1)),
      sent: true,
      responses: responses,
    );

    test('lists lint errors first, then plugs to connect, then Store drift', () {
      final items = findAttention(
        schemas: [networkRev4, telemetryRev1, systemSnaps],
        drafts: [networkDraft],
        snaps: seedSnaps(),
        storeSync: (id, device) => id == telemetryId ? StoreSync.notInStore : StoreSync.inSync,
        now: now,
      );
      expect(items.first, isA<LintAttention>().having((i) => i.schema, 'schema', networkId).having((i) => i.isDraft, 'draft', true));
      expect(items.whereType<PlugAttention>().single.plug.id, 'browser-proxy:proxy-state');
      expect(items.last, isA<StoreAttention>().having((i) => i.push, 'push', true));
      expect(items.whereType<LintAttention>().any((i) => i.schema == systemSnapsId), isFalse, reason: 'built-in');
    });

    test('a signed-out Store reports nothing about it', () {
      final items = findAttention(schemas: [telemetryRev1], drafts: const [], snaps: const [], now: now);
      expect(items.whereType<StoreAttention>(), isEmpty);
    });

    test('recent refused remote requests count; expired and old ones don’t', () {
      const refused = RemoteResponse(messageId: 'm1', device: 'GW-1.gw.acme', status: MessageStatus.unauthorized, body: null);
      final recent = request(created: now.subtract(const Duration(minutes: 5)), responses: {'GW-1.gw.acme': refused});
      final old = request(created: now.subtract(const Duration(days: 3)), responses: {'GW-1.gw.acme': refused});
      final expired = request(created: now.subtract(const Duration(hours: 2)));
      final items = findAttention(schemas: const [], drafts: const [], snaps: const [], requests: [recent, old, expired], now: now);
      final remote = items.whereType<RemoteAttention>().single;
      expect(remote.request, recent);
      expect(remote.failed, {'GW-1.gw.acme': DeviceRequestState.unauthorized});
    });
  });

  group('drafts', () {
    test('a draft counts when new or changed, not when it matches the signed revision', () {
      final same = networkRev4.copyWith(isDraft: true, baseRevision: 4);
      expect(isPendingDraft(same, networkRev4), isFalse);
      expect(isPendingDraft(networkDraft, networkRev4), isTrue);
      expect(isPendingDraft(same, null), isTrue, reason: 'not on this device');

      // Changes the revision diff doesn't list still count.
      final params = same.copyWith(
        views: [
          for (final v in same.views) v.name == 'wifi-admin' ? v.copyWith(parameters: {'band': const ParameterDef()}) : v,
        ],
      );
      expect(isPendingDraft(params, networkRev4), isTrue);
      expect(pendingDrafts([same, networkDraft, telemetryRev1.copyWith(isDraft: true)], [networkRev4]).length, 2);
    });
  });
}
