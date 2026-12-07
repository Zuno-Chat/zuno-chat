import 'package:zuno/core/location/maps_link.dart';
import 'package:zuno/core/platform/app_platform.dart';
import 'package:zuno/core/platform/platform_capabilities.dart';
import 'package:zuno/core/push/delivery/notification_delivery_mode.dart';
import 'package:zuno/core/updates/update_source.dart';

final androidCapabilities = capabilitiesFor(AppPlatform.android);

final iosCapabilities = capabilitiesFor(AppPlatform.ios);

PlatformCapabilities capabilitiesLike(
  PlatformCapabilities base, {
  bool? batteryExemption,
  bool? backgroundDataRestriction,
  bool? fullScreenIntent,
  bool? homeScreenShortcuts,
  bool? screenshotBlocking,
  bool? keyboardLearningOptOut,
  bool? thirdPartyKeyboardBlocking,
  bool? overlayHiding,
  bool? accessibilitySensitivity,
  bool? lockScreenCallUi,
  bool? notificationImages,
  bool? callKit,
  bool? vibrationPatterns,
  bool? signOutWipeKeepsProcess,
  bool? atomicDatabaseBatches,
  bool? nativeRefreshLock,
  bool? instantPushNotices,
  bool? notificationAvatars,
  bool? conversationNotifications,
  bool? voipRing,
  bool? nseNotifications,
  bool? nativeNotificationActions,
  bool? externalPaymentLinks,
  bool? videoReplayNeedsNewPlayer,
  AppLanguageSetting? appLanguage,
  MapsApp? mapsApp,
  List<NotificationDeliveryMode>? deliveryModes,
  Set<UpdateSource>? updateSources,
}) => PlatformCapabilities(
  batteryExemption: batteryExemption ?? base.batteryExemption,
  backgroundDataRestriction:
      backgroundDataRestriction ?? base.backgroundDataRestriction,
  fullScreenIntent: fullScreenIntent ?? base.fullScreenIntent,
  homeScreenShortcuts: homeScreenShortcuts ?? base.homeScreenShortcuts,
  screenshotBlocking: screenshotBlocking ?? base.screenshotBlocking,
  lockScreenCallUi: lockScreenCallUi ?? base.lockScreenCallUi,
  autostartSettings: base.autostartSettings,
  notificationImages: notificationImages ?? base.notificationImages,
  vibrationPatterns: vibrationPatterns ?? base.vibrationPatterns,
  deviceSafetyChecks: base.deviceSafetyChecks,
  keyboardLearningOptOut: keyboardLearningOptOut ?? base.keyboardLearningOptOut,
  thirdPartyKeyboardBlocking:
      thirdPartyKeyboardBlocking ?? base.thirdPartyKeyboardBlocking,
  overlayHiding: overlayHiding ?? base.overlayHiding,
  accessibilitySensitivity:
      accessibilitySensitivity ?? base.accessibilitySensitivity,
  callKit: callKit ?? base.callKit,
  playerNeedsMediaType: base.playerNeedsMediaType,
  videoReplayNeedsNewPlayer:
      videoReplayNeedsNewPlayer ?? base.videoReplayNeedsNewPlayer,
  recorderWritesOgg: base.recorderWritesOgg,
  callMuteByInputMixer: base.callMuteByInputMixer,
  signOutWipeKeepsProcess:
      signOutWipeKeepsProcess ?? base.signOutWipeKeepsProcess,
  locationServicesSettings: base.locationServicesSettings,
  atomicDatabaseBatches: atomicDatabaseBatches ?? base.atomicDatabaseBatches,
  nativeRefreshLock: nativeRefreshLock ?? base.nativeRefreshLock,
  instantPushNotices: instantPushNotices ?? base.instantPushNotices,
  notificationAvatars: notificationAvatars ?? base.notificationAvatars,
  conversationNotifications:
      conversationNotifications ?? base.conversationNotifications,
  voipRing: voipRing ?? base.voipRing,
  nseNotifications: nseNotifications ?? base.nseNotifications,
  nativeNotificationActions:
      nativeNotificationActions ?? base.nativeNotificationActions,
  notificationRetentionCheck: base.notificationRetentionCheck,
  cameraStopsInBackground: base.cameraStopsInBackground,
  systemBackButton: base.systemBackButton,
  externalPaymentLinks: externalPaymentLinks ?? base.externalPaymentLinks,
  nativeSensitiveFileExport: base.nativeSensitiveFileExport,
  nativeFileShare: base.nativeFileShare,
  recorderNeedsAudioSession: base.recorderNeedsAudioSession,
  tonesNeedAudioSession: base.tonesNeedAudioSession,
  nativeLogFloor: base.nativeLogFloor,
  appLanguage: appLanguage ?? base.appLanguage,
  mapsApp: mapsApp ?? base.mapsApp,
  deliveryModes: deliveryModes ?? base.deliveryModes,
  updateSources: updateSources ?? base.updateSources,
);
