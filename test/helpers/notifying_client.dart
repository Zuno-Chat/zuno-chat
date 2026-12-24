import 'package:matrix/matrix.dart';
import 'package:zuno/core/matrix/client/zuno_client.dart';

import 'fake_matrix.dart';

PushruleEvaluator notifyOnMessagesEvaluator({
  List<PushRule> override = const [],
}) => PushruleEvaluator.fromRuleset(
  PushRuleSet(
    override: override,
    underride: [
      PushRule(
        ruleId: '.m.rule.message',
        default$: true,
        enabled: true,
        conditions: [
          PushCondition(
            kind: 'event_match',
            key: 'type',
            pattern: 'm.room.message',
          ),
        ],
        actions: ['notify'],
      ),
    ],
  ),
);

class NotifyingClient extends Client {
  NotifyingClient()
    : super(
        'test',
        database: StoredMembersFakeDatabaseApi(),
        importantStateEvents: {...zunoImportantStateEvents},
      );

  @override
  String? prevBatch = 's1';

  @override
  PushruleEvaluator get pushruleEvaluator => notifyOnMessagesEvaluator();
}
