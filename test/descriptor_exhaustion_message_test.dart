// The descriptor ceiling is a real capacity limit, and its refusal must read
// like one. The strings below are the ones MEASURED when a third identity was
// booted under a 256 ceiling (see test/native/boot_budget_probe.dart).
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/veil_stack.dart';

void main() {
  test('the transport refusal is recognised', () {
    const measured =
        'VeilException(7): connect failed: I/O error: Too many open files '
        '(os error 24)';
    final said = describeDescriptorExhaustion(measured);
    expect(said, isNotNull);
    expect(said, contains('descriptor limit'));
    expect(said, contains('Take one identity offline'));
  });

  test('the runtime-creation refusal is recognised too', () {
    const measured =
        'VeilException(7): connect failed: failed to create tokio runtime: '
        'Too many open files (os error 24)';
    expect(describeDescriptorExhaustion(measured), isNotNull);
  });

  test('an unrelated failure is left to say what it actually was', () {
    expect(
      describeDescriptorExhaustion('TimeoutException after 0:00:45.000000'),
      isNull,
    );
    expect(
      describeDescriptorExhaustion(
        'NodePhase.stopped — the node reported no reason',
      ),
      isNull,
    );
    // A bind conflict is not exhaustion, and must not be dressed as one.
    expect(
      describeDescriptorExhaustion(
        'connect failed: Address already in use (os error 48)',
      ),
      isNull,
    );
  });
}
