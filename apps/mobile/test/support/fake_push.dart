import 'dart:async';
import 'dart:convert';

import 'package:passel/api/devices.dart';
import 'package:passel/push/messaging.dart';
import 'package:passel/push/notifications.dart';
import 'package:passel/push/push_message.dart';
import 'package:passel/push/push_store.dart';

import 'fake_auth.dart';

/// FCM, driven by the test: [nextToken] is what [token] answers, and the test adds rotations and
/// foreground messages.
final class FakePushMessaging implements PushMessaging {
  FakePushMessaging({this.nextToken = 'token-1'});

  String? nextToken;

  /// When set, [token] throws it, as FCM does without Google Play services.
  Object? tokenError;

  int tokenCalls = 0;
  int deletes = 0;

  final rotations = StreamController<String>.broadcast();
  final messages = StreamController<Map<String, Object?>>.broadcast();

  @override
  bool get available => true;

  @override
  Future<String?> token() async {
    tokenCalls++;
    if (tokenError case final error?) throw error;
    return nextToken;
  }

  @override
  Stream<String> get tokenRefreshes => rotations.stream;

  @override
  Stream<Map<String, Object?>> get foregroundMessages => messages.stream;

  @override
  Future<void> deleteToken() async => deletes++;
}

/// Notifications that record what was shown and what is still there, with a permission the test sets.
final class FakeNotifications implements LocalNotifications {
  FakeNotifications({this.allowed = false, this.grant = true});

  bool allowed;

  /// The app's notifications switched off in Android's settings, which the permission doesn't show.
  bool switchedOff = false;

  /// What the user answers when asked.
  bool grant;

  int requests = 0;
  final List<ItemCreatedPush> shown = [];

  /// The ids of the items whose notifications are there now.
  final Set<String> present = {};

  /// The ids of the items whose notifications were taken away, there or not.
  final List<String> cancelled = [];

  /// How often all of them were taken away.
  int clears = 0;

  /// When set, [cancel] and [clear] throw it.
  Object? cancelError;

  /// The test adds a tap on a notification.
  final taps = StreamController<void>.broadcast();

  @override
  Stream<void> get opened => taps.stream;

  @override
  Future<void> show(ItemCreatedPush push) async {
    shown.add(push);
    present.add(push.itemId);
  }

  @override
  Future<void> cancel(String itemId) async {
    if (cancelError case final error?) throw error;
    cancelled.add(itemId);
    present.remove(itemId);
  }

  @override
  Future<void> clear() async {
    if (cancelError case final error?) throw error;
    clears++;
    present.clear();
  }

  @override
  Future<bool> enabled() async => allowed && !switchedOff;

  @override
  Future<bool> requestPermission() async {
    requests++;
    allowed = grant;
    return allowed;
  }
}

final class FixedDeviceNames implements DeviceNames {
  const FixedDeviceNames(this.value);

  final String? value;

  @override
  Future<String?> name() async => value;
}

/// The device of the shared fixture `devices/device.json`, this installation's.
Device fixtureDevice() =>
    Device.tryParse(jsonDecode(fixture('devices/device.json')))!;

/// The shared fixture `devices/list.json`.
List<Device> fixtureDevices() =>
    Device.listFromJson(jsonDecode(fixture('devices/list.json')));

/// The `data` of the shared fixture `push/item-created.json`, for the fixture's device.
Map<String, Object?> fixturePush() =>
    (jsonDecode(fixture('push/item-created.json')) as Map<String, Object?>);

/// The `data` of the shared fixture `push/item-deleted.json`: the same item's, for the same device.
Map<String, Object?> fixtureDeletedPush() =>
    (jsonDecode(fixture('push/item-deleted.json')) as Map<String, Object?>);
