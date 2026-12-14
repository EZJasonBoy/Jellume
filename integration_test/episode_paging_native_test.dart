import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/apple_tv.dart';
import '../test/episode_paging_test.dart' as regression;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  regression.remotePaging(isAppleTv);
}
