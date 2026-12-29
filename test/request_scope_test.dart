import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';

void main() {
  test(
    'one signal per scope survives a parent cancellation and late reads',
    () async {
      final owner = RequestScope();
      final task = RequestScope.linked([owner]);
      final signal = task.whenCancelled;
      expect(task.whenCancelled, same(signal));
      var calls = 0;
      final listener = signal.then((_) => calls++);
      await Future<void>.delayed(Duration.zero);
      expect(calls, 0);

      owner.cancel();
      task.cancel();
      await listener;
      expect(calls, 1);
      expect(task.whenCancelled, same(signal));
      await RequestScope.linked([owner]).whenCancelled;
      await owner.whenCancelled;
    },
  );

  test('ending a linked wait leaves the owner and sibling usable', () async {
    final owner = RequestScope();
    final first = RequestScope.linked([owner]);
    final second = RequestScope.linked([owner]);
    final firstDone = first.whenCancelled;
    final secondDone = second.whenCancelled;
    first.cancel();
    await firstDone;
    expect(owner.cancelled, isFalse);
    expect(second.cancelled, isFalse);
    await second.delay(Duration.zero);
    owner.cancel();
    await secondDone;
  });
}
