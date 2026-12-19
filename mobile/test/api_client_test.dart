import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:surgical_consult_assistant/services/api_client.dart';
import 'package:surgical_consult_assistant/services/app_state.dart';

void main() {
  test('say and sayVoice send the turn client_id; without one, no client_id key', () async {
    final bodies = <String, Map<String, dynamic>>{};
    final mock = MockClient((req) async {
      bodies[req.url.path] = jsonDecode(req.body) as Map<String, dynamic>;
      return http.Response('[]', 200);
    });
    await http.runWithClient(() async {
      final api = ApiClient('http://x', userId: 'u');
      await api.say('hello', clientId: 'turn-1');
      expect(bodies['/api/conversation']!['client_id'], 'turn-1');
      await api.sayVoice(Uint8List(4), seconds: 1.2, clientId: 'turn-2');
      expect(bodies['/api/conversation/voice']!['client_id'], 'turn-2');
      expect(bodies['/api/conversation/voice']!['seconds'], 1.2);
      await api.say('again');
      expect(bodies['/api/conversation']!.containsKey('client_id'), isFalse);
    }, () => mock);
  });

  test('client ids: random, 24 to 64 characters, url-safe', () {
    final ids = List.generate(200, (_) => AppState.newClientId());
    expect(ids.toSet(), hasLength(200));
    for (final id in ids) {
      expect(id.length, inInclusiveRange(24, 64));
      expect(RegExp(r'^[A-Za-z0-9]+$').hasMatch(id), isTrue);
    }
  });
}
