// A browser editor must survive the renewal of its device delegation, and a
// renewal must never become a way to argue away a revocation.
//
// Why this exists: the device certificate is valid seven days and the owner's
// node re-issues it at half-validity. The renewed document arrives with the
// editor's next row, and the old code dropped it because a document was already
// on file - so every later edit failed its window check and the editor went
// silently read-only. The README named this as unsupported.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/state/group_crypto.dart';

Uint8List _doc(int marker) => Uint8List.fromList([marker, marker, marker]);

void main() {
  test('a renewed document replaces the stale one it supersedes', () {
    expect(
      editorDocumentRenewalAllowed(
        held: _doc(1),
        supplied: _doc(2),
        revokesDevice: (_) => false,
        endorsesNow: (_) => true,
      ),
      isTrue,
    );
  });

  test('a known revocation is never overridden by a peer document', () {
    final asked = <Uint8List>[];
    expect(
      editorDocumentRenewalAllowed(
        held: _doc(1),
        supplied: _doc(2),
        revokesDevice: (doc) {
          asked.add(doc);
          return doc[0] == 1; // the held document revokes this device
        },
        endorsesNow: (_) => true,
      ),
      isFalse,
    );
    // Refused on the held document, before even asking about the newcomer.
    expect(asked.length, 1);
  });

  test('a newcomer that revokes the device is refused too', () {
    expect(
      editorDocumentRenewalAllowed(
        held: _doc(1),
        supplied: _doc(2),
        revokesDevice: (doc) => doc[0] == 2,
        endorsesNow: (_) => true,
      ),
      isFalse,
    );
  });

  test('listing the key is not enough - it must be endorsed now', () {
    expect(
      editorDocumentRenewalAllowed(
        held: _doc(1),
        supplied: _doc(2),
        revokesDevice: (_) => false,
        // A replayed document whose window has already closed.
        endorsesNow: (_) => false,
      ),
      isFalse,
    );
  });

  test('an identical document is not a renewal', () {
    var endorsed = 0;
    expect(
      editorDocumentRenewalAllowed(
        held: _doc(1),
        supplied: _doc(1),
        revokesDevice: (_) => false,
        endorsesNow: (_) {
          endorsed++;
          return true;
        },
      ),
      isFalse,
    );
    expect(endorsed, 0);
  });

  test('nothing held and nothing supplied are both refused', () {
    expect(
      editorDocumentRenewalAllowed(
        held: null,
        supplied: _doc(2),
        revokesDevice: (_) => false,
        endorsesNow: (_) => true,
      ),
      isFalse,
    );
    expect(
      editorDocumentRenewalAllowed(
        held: _doc(1),
        supplied: Uint8List(0),
        revokesDevice: (_) => false,
        endorsesNow: (_) => true,
      ),
      isFalse,
    );
  });

  test('an unreadable document refuses rather than defaults to allowed', () {
    expect(
      editorDocumentRenewalAllowed(
        held: _doc(1),
        supplied: _doc(2),
        // What the caller does when the native check throws.
        revokesDevice: (_) => true,
        endorsesNow: (_) => true,
      ),
      isFalse,
    );
  });
}
