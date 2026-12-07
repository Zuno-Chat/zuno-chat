import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../location/maps_link.dart';
import '../push/delivery/notification_delivery_mode.dart';
import '../updates/update_source.dart';
import 'app_platform.dart';

enum AppLanguageSetting { inApp, systemSettings }

@immutable
class PlatformCapabilities {
  final bool batteryExemption;
  final bool backgroundDataRestriction;
  final bool fullScreenIntent;
  final bool homeScreenShortcuts;
  final bool screenshotBlocking;
  final bool lockScreenCallUi;
  final bool autostartSettings;
  final bool notificationImages;
  final bool vibrationPatterns;
  final bool deviceSafetyChecks;
  final bool keyboardLearningOptOut;
  final bool thirdPartyKeyboardBlocking;
  final bool overlayHiding;
  final bool accessibilitySensitivity;
  final bool callKit;
  final bool playerNeedsMediaType;
  final bool videoReplayNeedsNewPlayer;
  final bool recorderWritesOgg;
  final bool callMuteByInputMixer;
  final bool signOutWipeKeepsProcess;
  final bool locationServicesSettings;
  final bool atomicDatabaseBatches;
  final bool nativeRefreshLock;
  final bool instantPushNotices;
  final bool notificationAvatars;
  final bool conversationNotifications;
  final bool voipRing;
  final bool nseNotifications;
  final bool nativeNotificationActions;
  final bool notificationRetentionCheck;
  final bool cameraStopsInBackground;
  final bool systemBackButton;
  final bool externalPaymentLinks;
  final bool nativeSensitiveFileExport;
  final bool nativeFileShare;
  final bool recorderNeedsAudioSession;
  final bool tonesNeedAudioSession;
  final bool nativeLogFloor;
  final AppLanguageSetting appLanguage;
  final MapsApp mapsApp;
  final List<NotificationDeliveryMode> deliveryModes;
  final Set<UpdateSource> updateSources;

  const PlatformCapabilities({
    required this.batteryExemption,
    required this.backgroundDataRestriction,
    required this.fullScreenIntent,
    required this.homeScreenShortcuts,
    required this.screenshotBlocking,
    required this.lockScreenCallUi,
    required this.autostartSettings,
    required this.notificationImages,
    required this.vibrationPatterns,
    required this.deviceSafetyChecks,
    required this.keyboardLearningOptOut,
    required this.thirdPartyKeyboardBlocking,
    required this.overlayHiding,
    required this.accessibilitySensitivity,
    required this.callKit,
    required this.playerNeedsMediaType,
    required this.videoReplayNeedsNewPlayer,
    required this.recorderWritesOgg,
    required this.callMuteByInputMixer,
    required this.signOutWipeKeepsProcess,
    required this.locationServicesSettings,
    required this.atomicDatabaseBatches,
    required this.nativeRefreshLock,
    required this.instantPushNotices,
    required this.notificationAvatars,
    required this.conversationNotifications,
    required this.voipRing,
    required this.nseNotifications,
    required this.nativeNotificationActions,
    required this.notificationRetentionCheck,
    required this.cameraStopsInBackground,
    required this.systemBackButton,
    required this.externalPaymentLinks,
    required this.nativeSensitiveFileExport,
    required this.nativeFileShare,
    required this.recorderNeedsAudioSession,
    required this.tonesNeedAudioSession,
    required this.nativeLogFloor,
    required this.appLanguage,
    required this.mapsApp,
    required this.deliveryModes,
    required this.updateSources,
  });
}

PlatformCapabilities capabilitiesFor(AppPlatform platform) =>
    switch (platform) {
      AppPlatform.android => const PlatformCapabilities(
        batteryExemption: true,
        backgroundDataRestriction: true,
        fullScreenIntent: true,
        homeScreenShortcuts: true,
        screenshotBlocking: true,
        lockScreenCallUi: true,
        autostartSettings: true,
        notificationImages: true,
        vibrationPatterns: true,
        deviceSafetyChecks: true,
        keyboardLearningOptOut: true,
        thirdPartyKeyboardBlocking: false,
        overlayHiding: true,
        accessibilitySensitivity: true,
        callKit: false,
        playerNeedsMediaType: false,
        videoReplayNeedsNewPlayer: true,
        recorderWritesOgg: true,
        callMuteByInputMixer: false,
        signOutWipeKeepsProcess: false,
        locationServicesSettings: true,
        atomicDatabaseBatches: true,
        nativeRefreshLock: true,
        instantPushNotices: true,
        notificationAvatars: true,
        conversationNotifications: true,
        voipRing: false,
        nseNotifications: false,
        nativeNotificationActions: false,
        notificationRetentionCheck: false,
        cameraStopsInBackground: false,
        systemBackButton: true,
        externalPaymentLinks: true,
        nativeSensitiveFileExport: false,
        nativeFileShare: true,
        recorderNeedsAudioSession: false,
        tonesNeedAudioSession: false,
        nativeLogFloor: true,
        appLanguage: AppLanguageSetting.inApp,
        mapsApp: MapsApp.geoIntent,
        deliveryModes: [
          NotificationDeliveryMode.fcm,
          NotificationDeliveryMode.unifiedPush,
          NotificationDeliveryMode.backgroundService,
        ],
        updateSources: {UpdateSource.play, UpdateSource.website},
      ),
      AppPlatform.ios => const PlatformCapabilities(
        batteryExemption: false,
        backgroundDataRestriction: false,
        fullScreenIntent: false,
        homeScreenShortcuts: false,
        screenshotBlocking: false,
        lockScreenCallUi: false,
        autostartSettings: false,
        notificationImages: false,
        vibrationPatterns: false,
        deviceSafetyChecks: false,
        keyboardLearningOptOut: false,
        thirdPartyKeyboardBlocking: true,
        overlayHiding: false,
        accessibilitySensitivity: false,
        callKit: true,
        playerNeedsMediaType: true,
        videoReplayNeedsNewPlayer: false,
        recorderWritesOgg: false,
        callMuteByInputMixer: true,
        signOutWipeKeepsProcess: true,
        locationServicesSettings: false,
        atomicDatabaseBatches: false,
        nativeRefreshLock: false,
        instantPushNotices: false,
        notificationAvatars: false,
        conversationNotifications: false,
        voipRing: true,
        nseNotifications: true,
        nativeNotificationActions: true,
        notificationRetentionCheck: true,
        cameraStopsInBackground: true,
        systemBackButton: false,
        externalPaymentLinks: false,
        nativeSensitiveFileExport: true,
        nativeFileShare: false,
        recorderNeedsAudioSession: true,
        tonesNeedAudioSession: true,
        nativeLogFloor: false,
        appLanguage: AppLanguageSetting.systemSettings,
        mapsApp: MapsApp.appleMaps,
        deliveryModes: [NotificationDeliveryMode.apns],
        updateSources: {UpdateSource.appStore},
      ),
    };

PlatformCapabilities _ambientCapabilities = capabilitiesFor(currentAppPlatform);

PlatformCapabilities get ambientCapabilities => _ambientCapabilities;

@visibleForTesting
set ambientCapabilities(PlatformCapabilities capabilities) =>
    _ambientCapabilities = capabilities;

final platformCapabilitiesProvider = Provider<PlatformCapabilities>(
  (ref) => ambientCapabilities,
);

final operatingSystemVersionProvider = Provider<String>(
  (ref) => Platform.operatingSystemVersion,
);
