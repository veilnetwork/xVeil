import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';
import 'app_localizations_es.dart';
import 'app_localizations_ru.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppL10n
/// returned by `AppL10n.of(context)`.
///
/// Applications need to include `AppL10n.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'l10n/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppL10n.localizationsDelegates,
///   supportedLocales: AppL10n.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppL10n.supportedLocales
/// property.
abstract class AppL10n {
  AppL10n(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppL10n of(BuildContext context) {
    return Localizations.of<AppL10n>(context, AppL10n)!;
  }

  static const LocalizationsDelegate<AppL10n> delegate = _AppL10nDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('es'),
    Locale('ru'),
  ];

  /// No description provided for @loginHint.
  ///
  /// In en, this message translates to:
  /// **'Create your first identity or restore an existing one'**
  String get loginHint;

  /// No description provided for @linkAutoHint.
  ///
  /// In en, this message translates to:
  /// **'Discovery nodes will see this device’s network address.'**
  String get linkAutoHint;

  /// No description provided for @linkManualHint.
  ///
  /// In en, this message translates to:
  /// **'To connect over the internet, add a node on the next screen.'**
  String get linkManualHint;

  /// No description provided for @linkSetupTitle.
  ///
  /// In en, this message translates to:
  /// **'Set up this device'**
  String get linkSetupTitle;

  /// No description provided for @loginPattern.
  ///
  /// In en, this message translates to:
  /// **'Pattern'**
  String get loginPattern;

  /// No description provided for @loginBio.
  ///
  /// In en, this message translates to:
  /// **'Biometrics'**
  String get loginBio;

  /// No description provided for @loginClear.
  ///
  /// In en, this message translates to:
  /// **'Clear'**
  String get loginClear;

  /// No description provided for @loginShow.
  ///
  /// In en, this message translates to:
  /// **'Show password'**
  String get loginShow;

  /// No description provided for @loginHide.
  ///
  /// In en, this message translates to:
  /// **'Hide password'**
  String get loginHide;

  /// No description provided for @loginSetup.
  ///
  /// In en, this message translates to:
  /// **'Create or restore'**
  String get loginSetup;

  /// No description provided for @loginSlow.
  ///
  /// In en, this message translates to:
  /// **'Startup is taking longer than usual…'**
  String get loginSlow;

  /// No description provided for @loginAuto.
  ///
  /// In en, this message translates to:
  /// **'Find network automatically'**
  String get loginAuto;

  /// No description provided for @loginOwn.
  ///
  /// In en, this message translates to:
  /// **'Use only my nodes'**
  String get loginOwn;

  /// No description provided for @loginStage.
  ///
  /// In en, this message translates to:
  /// **'Step {step} of 3'**
  String loginStage(int step);

  /// No description provided for @appName.
  ///
  /// In en, this message translates to:
  /// **'xVeil'**
  String get appName;

  /// No description provided for @actionContinue.
  ///
  /// In en, this message translates to:
  /// **'Continue'**
  String get actionContinue;

  /// No description provided for @actionBack.
  ///
  /// In en, this message translates to:
  /// **'Back'**
  String get actionBack;

  /// No description provided for @actionCancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get actionCancel;

  /// No description provided for @actionDone.
  ///
  /// In en, this message translates to:
  /// **'Done'**
  String get actionDone;

  /// No description provided for @actionCopy.
  ///
  /// In en, this message translates to:
  /// **'Copy'**
  String get actionCopy;

  /// No description provided for @actionRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove'**
  String get actionRemove;

  /// No description provided for @preparingTitle.
  ///
  /// In en, this message translates to:
  /// **'Setting up your node'**
  String get preparingTitle;

  /// No description provided for @preparingBody.
  ///
  /// In en, this message translates to:
  /// **'Provisioning your identity on this device. This can take a little while — please wait.'**
  String get preparingBody;

  /// No description provided for @preparingFirstRunTitle.
  ///
  /// In en, this message translates to:
  /// **'Creating this identity'**
  String get preparingFirstRunTitle;

  /// No description provided for @preparingFirstRunBody.
  ///
  /// In en, this message translates to:
  /// **'A one-time setup — a proof-of-work that makes the identity hard to forge. Seconds on a computer; on a phone, several minutes or more. It only runs the first time — switching to it later is instant.'**
  String get preparingFirstRunBody;

  /// No description provided for @preparingUnlockTitle.
  ///
  /// In en, this message translates to:
  /// **'Opening your container'**
  String get preparingUnlockTitle;

  /// No description provided for @preparingUnlockBody.
  ///
  /// In en, this message translates to:
  /// **'Deriving your key and decrypting on this device — this is deliberately slow to resist guessing. Please wait a moment.'**
  String get preparingUnlockBody;

  /// No description provided for @onboardWelcomeTitle.
  ///
  /// In en, this message translates to:
  /// **'Welcome to xVeil'**
  String get onboardWelcomeTitle;

  /// No description provided for @onboardWelcomeBody.
  ///
  /// In en, this message translates to:
  /// **'A decentralized, censorship-resistant messenger. No phone number. No central server. Your identity and your messages stay with you.'**
  String get onboardWelcomeBody;

  /// No description provided for @onboardCreateIdentity.
  ///
  /// In en, this message translates to:
  /// **'Create a new identity'**
  String get onboardCreateIdentity;

  /// No description provided for @onboardCreateIdentitySub.
  ///
  /// In en, this message translates to:
  /// **'Generate a fresh sovereign key on this device'**
  String get onboardCreateIdentitySub;

  /// No description provided for @onboardNoRecoveryPhrase.
  ///
  /// In en, this message translates to:
  /// **'This device could not produce a recovery phrase, so no identity was created. Without one, an identity could never be restored — try again, or restore an existing identity instead.'**
  String get onboardNoRecoveryPhrase;

  /// No description provided for @onboardRestoreIdentity.
  ///
  /// In en, this message translates to:
  /// **'Restore an identity'**
  String get onboardRestoreIdentity;

  /// No description provided for @onboardRestoreIdentitySub.
  ///
  /// In en, this message translates to:
  /// **'With the recovery certificate you saved for it'**
  String get onboardRestoreIdentitySub;

  /// No description provided for @onboardRestoreBody.
  ///
  /// In en, this message translates to:
  /// **'Choose a certificate file or paste its contents.'**
  String get onboardRestoreBody;

  /// No description provided for @onboardLinkDevice.
  ///
  /// In en, this message translates to:
  /// **'Link to a device you already use'**
  String get onboardLinkDevice;

  /// No description provided for @onboardLinkDeviceSub.
  ///
  /// In en, this message translates to:
  /// **'No recovery phrase needed — approve this device from the one you already have'**
  String get onboardLinkDeviceSub;

  /// No description provided for @onboardLinkDeviceBody.
  ///
  /// In en, this message translates to:
  /// **'This device gets a temporary identity of its own so it can reach the network. Once you approve it from your existing device, it joins your identity and the temporary one stops mattering. Keep your recovery phrase where it is — you will not be asked for it here.'**
  String get onboardLinkDeviceBody;

  /// No description provided for @onboardSetupFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not create the encrypted container. Check that there is free space on the device and try again.'**
  String get onboardSetupFailed;

  /// No description provided for @sshConfirmHostTitle.
  ///
  /// In en, this message translates to:
  /// **'Is this the right server?'**
  String get sshConfirmHostTitle;

  /// No description provided for @sshConfirmHostBody.
  ///
  /// In en, this message translates to:
  /// **'This is the first connection to {host}, so there is nothing to compare its identity against yet. Check the fingerprint below against the one the server shows — on the server itself, not over this connection. If they differ, someone is sitting between you and it.'**
  String sshConfirmHostBody(Object host);

  /// No description provided for @sshConfirmHostHint.
  ///
  /// In en, this message translates to:
  /// **'Run this on the server: ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub'**
  String get sshConfirmHostHint;

  /// No description provided for @sshConfirmHostAccept.
  ///
  /// In en, this message translates to:
  /// **'It matches, continue'**
  String get sshConfirmHostAccept;

  /// No description provided for @sshHostNotConfirmed.
  ///
  /// In en, this message translates to:
  /// **'Connection cancelled: the server identity was not confirmed.'**
  String get sshHostNotConfirmed;

  /// No description provided for @storageUnavailableTitle.
  ///
  /// In en, this message translates to:
  /// **'Secure storage is unavailable'**
  String get storageUnavailableTitle;

  /// No description provided for @storageUnavailableBody.
  ///
  /// In en, this message translates to:
  /// **'xVeil could not load the component that encrypts everything it stores. It will not start without it: continuing would mean a password that protects nothing and data that disappears when the app closes.'**
  String get storageUnavailableBody;

  /// No description provided for @storageUnavailableAction.
  ///
  /// In en, this message translates to:
  /// **'This build is damaged or incomplete. Install xVeil again from the release page. Nothing that was already stored on this device has been touched.'**
  String get storageUnavailableAction;

  /// No description provided for @startupFailedTitle.
  ///
  /// In en, this message translates to:
  /// **'xVeil could not start'**
  String get startupFailedTitle;

  /// No description provided for @startupFailedAction.
  ///
  /// In en, this message translates to:
  /// **'Close xVeil and open it again. If the error returns, include the diagnostic report when asking for help.'**
  String get startupFailedAction;

  /// No description provided for @startupPreferencesBusy.
  ///
  /// In en, this message translates to:
  /// **'The settings file is in use. Wait a moment, then try again.'**
  String get startupPreferencesBusy;

  /// No description provided for @startupPreferencesFormatFailed.
  ///
  /// In en, this message translates to:
  /// **'The profile settings are damaged or use an unsupported format. The original file was preserved.'**
  String get startupPreferencesFormatFailed;

  /// No description provided for @startupPreferencesUnsafeAncestor.
  ///
  /// In en, this message translates to:
  /// **'xVeil could not open the profile settings because a folder on the path failed the security check.'**
  String get startupPreferencesUnsafeAncestor;

  /// No description provided for @startupPreferencesAncestorNotDirectory.
  ///
  /// In en, this message translates to:
  /// **'xVeil could not open the profile settings because an item on the path is not a folder.'**
  String get startupPreferencesAncestorNotDirectory;

  /// No description provided for @startupPreferencesAncestorOwner.
  ///
  /// In en, this message translates to:
  /// **'xVeil could not open the profile settings because a folder on the path has an owner the app does not trust.'**
  String get startupPreferencesAncestorOwner;

  /// No description provided for @startupPreferencesAncestorPermissions.
  ///
  /// In en, this message translates to:
  /// **'xVeil could not open the profile settings. The permissions on a folder along the path include a grant that lets another account or group modify it.'**
  String get startupPreferencesAncestorPermissions;

  /// No description provided for @startupPreferencesAncestorDepth.
  ///
  /// In en, this message translates to:
  /// **'The check failed at folder level {depth}, where 0 is the folder where the check began.'**
  String startupPreferencesAncestorDepth(int depth);

  /// No description provided for @startupAclWarningTitle.
  ///
  /// In en, this message translates to:
  /// **'Review access permissions'**
  String get startupAclWarningTitle;

  /// No description provided for @startupAclWarningRisk.
  ///
  /// In en, this message translates to:
  /// **'Other accounts have permissions on the folders listed below. Write or delete access can let them alter or replace stored data. Access to each file also depends on its own permissions.'**
  String get startupAclWarningRisk;

  /// No description provided for @startupAclFileWarningRisk.
  ///
  /// In en, this message translates to:
  /// **'Other accounts may have access to this file under the permissions shown below.'**
  String get startupAclFileWarningRisk;

  /// No description provided for @startupAclGrant.
  ///
  /// In en, this message translates to:
  /// **'{account} — {rights}'**
  String startupAclGrant(String account, String rights);

  /// No description provided for @startupAclOwner.
  ///
  /// In en, this message translates to:
  /// **'Owner {account} can change permissions'**
  String startupAclOwner(String account);

  /// No description provided for @startupAclEveryone.
  ///
  /// In en, this message translates to:
  /// **'Other users'**
  String get startupAclEveryone;

  /// No description provided for @startupAclDetails.
  ///
  /// In en, this message translates to:
  /// **'Extended ACL'**
  String get startupAclDetails;

  /// No description provided for @startupAclRead.
  ///
  /// In en, this message translates to:
  /// **'read or list'**
  String get startupAclRead;

  /// No description provided for @startupAclWrite.
  ///
  /// In en, this message translates to:
  /// **'write'**
  String get startupAclWrite;

  /// No description provided for @startupAclExecute.
  ///
  /// In en, this message translates to:
  /// **'execute or traverse'**
  String get startupAclExecute;

  /// No description provided for @startupAclDelete.
  ///
  /// In en, this message translates to:
  /// **'delete or rename'**
  String get startupAclDelete;

  /// No description provided for @startupAclDeleteChildren.
  ///
  /// In en, this message translates to:
  /// **'delete contents'**
  String get startupAclDeleteChildren;

  /// No description provided for @startupAclChangePermissions.
  ///
  /// In en, this message translates to:
  /// **'change permissions'**
  String get startupAclChangePermissions;

  /// No description provided for @startupAclChangeOwner.
  ///
  /// In en, this message translates to:
  /// **'change owner'**
  String get startupAclChangeOwner;

  /// No description provided for @startupAclFullControl.
  ///
  /// In en, this message translates to:
  /// **'full control'**
  String get startupAclFullControl;

  /// No description provided for @startupAclOther.
  ///
  /// In en, this message translates to:
  /// **'other access'**
  String get startupAclOther;

  /// No description provided for @startupRuntimeDirectoryFailed.
  ///
  /// In en, this message translates to:
  /// **'xVeil needs a protected folder for the files that control its network connection. You can open your local data without network access, choose a folder on a local drive, or ask your administrator for help.'**
  String get startupRuntimeDirectoryFailed;

  /// No description provided for @startupRuntimeConsentTitle.
  ///
  /// In en, this message translates to:
  /// **'Review access to network control files'**
  String get startupRuntimeConsentTitle;

  /// No description provided for @startupRuntimeConsentRisk.
  ///
  /// In en, this message translates to:
  /// **'Other accounts can modify the folders shown below. This can let them replace or interfere with the files that control your connection. xVeil can start the node if you accept this risk.'**
  String get startupRuntimeConsentRisk;

  /// No description provided for @startupRuntimeConsentScope.
  ///
  /// In en, this message translates to:
  /// **'Your choice applies to this location and the permissions shown. xVeil may leave temporary files behind if it cannot safely remove them.'**
  String get startupRuntimeConsentScope;

  /// No description provided for @startupRuntimeConsentOnce.
  ///
  /// In en, this message translates to:
  /// **'Start node until restart'**
  String get startupRuntimeConsentOnce;

  /// No description provided for @startupRuntimeConsentRemember.
  ///
  /// In en, this message translates to:
  /// **'Start node and remember my choice'**
  String get startupRuntimeConsentRemember;

  /// No description provided for @startupAcceptedAccessTitle.
  ///
  /// In en, this message translates to:
  /// **'Accepted access warnings'**
  String get startupAcceptedAccessTitle;

  /// No description provided for @startupRuntimeChecking.
  ///
  /// In en, this message translates to:
  /// **'Checking access to the network control folders…'**
  String get startupRuntimeChecking;

  /// No description provided for @startupRuntimeStillBlocked.
  ///
  /// In en, this message translates to:
  /// **'Check complete. A protected folder is still needed to connect to the network.'**
  String get startupRuntimeStillBlocked;

  /// No description provided for @startupRuntimeOpenOffline.
  ///
  /// In en, this message translates to:
  /// **'Open without network'**
  String get startupRuntimeOpenOffline;

  /// No description provided for @startupRuntimeChooseFolder.
  ///
  /// In en, this message translates to:
  /// **'Choose a different folder'**
  String get startupRuntimeChooseFolder;

  /// No description provided for @startupRuntimePickerFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not open the folder chooser. Try again.'**
  String get startupRuntimePickerFailed;

  /// No description provided for @startupRuntimeInvalidPath.
  ///
  /// In en, this message translates to:
  /// **'This path does not identify a supported local folder.'**
  String get startupRuntimeInvalidPath;

  /// No description provided for @startupRuntimeUnsafeAncestor.
  ///
  /// In en, this message translates to:
  /// **'The owner or access rights allow changes to this folder or its contents by another account.'**
  String get startupRuntimeUnsafeAncestor;

  /// No description provided for @startupRuntimeInsufficientPrivacy.
  ///
  /// In en, this message translates to:
  /// **'xVeil needs a folder owned by your account with private access.'**
  String get startupRuntimeInsufficientPrivacy;

  /// No description provided for @startupRuntimeNameExhausted.
  ///
  /// In en, this message translates to:
  /// **'All temporary folder names are in use here. Choose another folder or try again later.'**
  String get startupRuntimeNameExhausted;

  /// No description provided for @startupRuntimeCannotWrite.
  ///
  /// In en, this message translates to:
  /// **'xVeil could not create or write its private subfolder here. Check your account’s write access and available disk space.'**
  String get startupRuntimeCannotWrite;

  /// No description provided for @startupRuntimeCannotVerify.
  ///
  /// In en, this message translates to:
  /// **'Windows could not provide the folder information xVeil needs to verify access.'**
  String get startupRuntimeCannotVerify;

  /// No description provided for @preferencesStagingAccessRefused.
  ///
  /// In en, this message translates to:
  /// **'xVeil could not verify private access to its temporary or lock file. Check the folder’s inherited permissions before saving again.'**
  String get preferencesStagingAccessRefused;

  /// No description provided for @preferencesAccessPolicyNotPreserved.
  ///
  /// In en, this message translates to:
  /// **'xVeil could not save the settings while preserving the file’s owner or access permissions. Review the file’s access settings or ask your administrator.'**
  String get preferencesAccessPolicyNotPreserved;

  /// No description provided for @profileAclContinueOnce.
  ///
  /// In en, this message translates to:
  /// **'Continue once'**
  String get profileAclContinueOnce;

  /// No description provided for @profileAclRememberChoice.
  ///
  /// In en, this message translates to:
  /// **'Continue and remember my choice'**
  String get profileAclRememberChoice;

  /// No description provided for @profileAclResetTitle.
  ///
  /// In en, this message translates to:
  /// **'Forget saved permission decisions'**
  String get profileAclResetTitle;

  /// No description provided for @profileAclResetHint.
  ///
  /// In en, this message translates to:
  /// **'Applies to all xVeil profiles for this system account.'**
  String get profileAclResetHint;

  /// No description provided for @profileAclResetConfirm.
  ///
  /// In en, this message translates to:
  /// **'Remove remembered choices for all profiles in this system account? xVeil will check the permissions again after restart.'**
  String get profileAclResetConfirm;

  /// No description provided for @profileAclResetDone.
  ///
  /// In en, this message translates to:
  /// **'Saved permission decisions cleared. Restart xVeil to check permissions again.'**
  String get profileAclResetDone;

  /// No description provided for @profileAclResetFailed.
  ///
  /// In en, this message translates to:
  /// **'xVeil could not clear all saved permission decisions. Check access to your system account’s secure storage.'**
  String get profileAclResetFailed;

  /// No description provided for @startupAclCorrectionHint.
  ///
  /// In en, this message translates to:
  /// **'Check access in the properties of the files or folders or ask your system administrator. Your choice applies to each listed item and its current permissions.'**
  String get startupAclCorrectionHint;

  /// No description provided for @startupAclInvalidPath.
  ///
  /// In en, this message translates to:
  /// **'The profile path is invalid or points outside a local drive. Check the configured profile location.'**
  String get startupAclInvalidPath;

  /// No description provided for @startupAclAccessDenied.
  ///
  /// In en, this message translates to:
  /// **'The operating system denied access to part of the profile path. Check whether your account has access or ask your administrator.'**
  String get startupAclAccessDenied;

  /// No description provided for @startupAclLinkedPath.
  ///
  /// In en, this message translates to:
  /// **'The profile path passes through a link or a Windows junction. Check the configured profile location.'**
  String get startupAclLinkedPath;

  /// No description provided for @startupAclExpectedFolder.
  ///
  /// In en, this message translates to:
  /// **'An item in the profile path occupies the place where xVeil expects a folder. Check the profile location.'**
  String get startupAclExpectedFolder;

  /// No description provided for @startupAclExpectedFile.
  ///
  /// In en, this message translates to:
  /// **'A folder occupies the place where xVeil expects the settings file. Check the profile location.'**
  String get startupAclExpectedFile;

  /// No description provided for @startupAclInsufficientPrivacy.
  ///
  /// In en, this message translates to:
  /// **'xVeil could not verify the required ownership or permissions for the profile. Review them in your system settings or ask your administrator.'**
  String get startupAclInsufficientPrivacy;

  /// No description provided for @startupAclPathChanged.
  ///
  /// In en, this message translates to:
  /// **'A file or folder changed while xVeil was opening it. Close other apps using the profile and reopen xVeil.'**
  String get startupAclPathChanged;

  /// No description provided for @startupAclFilesystemUnavailable.
  ///
  /// In en, this message translates to:
  /// **'xVeil could not open or read part of the profile path. Check the drive and your account’s access.'**
  String get startupAclFilesystemUnavailable;

  /// No description provided for @startupAclLockInvalid.
  ///
  /// In en, this message translates to:
  /// **'The profile coordination file is invalid. Close other instances of xVeil. If the problem persists, copy a report for your administrator.'**
  String get startupAclLockInvalid;

  /// No description provided for @startupAclStorageRoleUnavailable.
  ///
  /// In en, this message translates to:
  /// **'xVeil could not open the profile’s storage records. Check that the storage drive is available and copy a report if the problem persists.'**
  String get startupAclStorageRoleUnavailable;

  /// No description provided for @startupProfileChoiceUnreadable.
  ///
  /// In en, this message translates to:
  /// **'xVeil could not read the saved profile choice. Check the drive and your account’s access, then reopen xVeil.'**
  String get startupProfileChoiceUnreadable;

  /// No description provided for @startupProfileChoiceInvalid.
  ///
  /// In en, this message translates to:
  /// **'The saved profile choice contains an invalid profile name. Select an existing profile at launch or ask your administrator to correct the saved choice.'**
  String get startupProfileChoiceInvalid;

  /// No description provided for @startupAclApprovalFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not save your choice. You can try again or close xVeil.'**
  String get startupAclApprovalFailed;

  /// No description provided for @startupAclClose.
  ///
  /// In en, this message translates to:
  /// **'Do not start'**
  String get startupAclClose;

  /// No description provided for @startupAclContinueOnce.
  ///
  /// In en, this message translates to:
  /// **'Start and allow until restart'**
  String get startupAclContinueOnce;

  /// No description provided for @startupAclRemember.
  ///
  /// In en, this message translates to:
  /// **'Start and remember my choice'**
  String get startupAclRemember;

  /// No description provided for @startupAclRecheck.
  ///
  /// In en, this message translates to:
  /// **'Check permissions again'**
  String get startupAclRecheck;

  /// No description provided for @startupRetry.
  ///
  /// In en, this message translates to:
  /// **'Try again'**
  String get startupRetry;

  /// No description provided for @storageTitle.
  ///
  /// In en, this message translates to:
  /// **'How should we store your data?'**
  String get storageTitle;

  /// No description provided for @storageHiddenTitle.
  ///
  /// In en, this message translates to:
  /// **'Hidden space'**
  String get storageHiddenTitle;

  /// No description provided for @storageHiddenBody.
  ///
  /// In en, this message translates to:
  /// **'Your chats and keys live in a deniable encrypted container. An adversary who seizes your device cannot prove the data even exists.'**
  String get storageHiddenBody;

  /// No description provided for @storagePlainTitle.
  ///
  /// In en, this message translates to:
  /// **'Plain storage'**
  String get storagePlainTitle;

  /// No description provided for @storagePlainBody.
  ///
  /// In en, this message translates to:
  /// **'Faster to set up, but the existence of your data is visible to anyone who inspects the device.'**
  String get storagePlainBody;

  /// No description provided for @storagePlainWarning.
  ///
  /// In en, this message translates to:
  /// **'Not recommended for high-risk users. Choose this only if deniability is not a concern for you.'**
  String get storagePlainWarning;

  /// No description provided for @lockPasswordHint.
  ///
  /// In en, this message translates to:
  /// **'Enter your password'**
  String get lockPasswordHint;

  /// No description provided for @lockUnlock.
  ///
  /// In en, this message translates to:
  /// **'Unlock'**
  String get lockUnlock;

  /// No description provided for @lockWrong.
  ///
  /// In en, this message translates to:
  /// **'Wrong password'**
  String get lockWrong;

  /// No description provided for @lockStorageBusy.
  ///
  /// In en, this message translates to:
  /// **'Storage is busy. Try again. If it persists, quit xVeil completely and reopen it.'**
  String get lockStorageBusy;

  /// No description provided for @lockStorageOpenFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not open storage. Try again. If it persists, save a diagnostic report.'**
  String get lockStorageOpenFailed;

  /// No description provided for @lockTeardownIncomplete.
  ///
  /// In en, this message translates to:
  /// **'This lock did not finish: a node or VPN tunnel may still be running until the app is fully closed. Quit and reopen the app to be sure.'**
  String get lockTeardownIncomplete;

  /// No description provided for @lockNotificationClearIncomplete.
  ///
  /// In en, this message translates to:
  /// **'Some system notifications may still be visible. You can dismiss any remaining notifications from xVeil manually.'**
  String get lockNotificationClearIncomplete;

  /// No description provided for @lockWipe.
  ///
  /// In en, this message translates to:
  /// **'Clear all data'**
  String get lockWipe;

  /// No description provided for @lockWipeBody.
  ///
  /// In en, this message translates to:
  /// **'This permanently deletes the container and EVERY identity inside it — including any hidden or decoy ones. This cannot be undone: without the container the data is unrecoverable, even with the right password.'**
  String get lockWipeBody;

  /// No description provided for @profileWipeBody.
  ///
  /// In en, this message translates to:
  /// **'This permanently deletes all identities in this profile, including hidden, encrypted and unencrypted storage, along with their data, settings, saved sign-in and downloaded models. Other profiles and external folders are preserved.'**
  String get profileWipeBody;

  /// No description provided for @lockWipeTypePrompt.
  ///
  /// In en, this message translates to:
  /// **'To confirm permanent deletion, type this phrase exactly:'**
  String get lockWipeTypePrompt;

  /// No description provided for @lockWipePhrase.
  ///
  /// In en, this message translates to:
  /// **'I understand the consequences'**
  String get lockWipePhrase;

  /// No description provided for @lockWipeConfirm.
  ///
  /// In en, this message translates to:
  /// **'Delete forever'**
  String get lockWipeConfirm;

  /// No description provided for @lockWipeLeftTitle.
  ///
  /// In en, this message translates to:
  /// **'Some of it is still on this device'**
  String get lockWipeLeftTitle;

  /// No description provided for @lockWipeLeftContainer.
  ///
  /// In en, this message translates to:
  /// **'The container could not be deleted and is still on this device.'**
  String get lockWipeLeftContainer;

  /// No description provided for @lockWipeLeftFiles.
  ///
  /// In en, this message translates to:
  /// **'The large files kept beside the container could not be deleted and are still on this device.'**
  String get lockWipeLeftFiles;

  /// No description provided for @lockWipeLeftBoth.
  ///
  /// In en, this message translates to:
  /// **'Neither the container nor the large files kept beside it could be deleted, and both are still on this device.'**
  String get lockWipeLeftBoth;

  /// No description provided for @lockWipeLeftSpeechModel.
  ///
  /// In en, this message translates to:
  /// **'The downloaded speech model could not be deleted and is still on this device.'**
  String get lockWipeLeftSpeechModel;

  /// No description provided for @lockWipeLeftRewrite.
  ///
  /// In en, this message translates to:
  /// **'Temporary copies of the container could not be deleted.'**
  String get lockWipeLeftRewrite;

  /// No description provided for @lockWipeLeftRewriteUnknown.
  ///
  /// In en, this message translates to:
  /// **'Could not check whether temporary copies of the container remain.'**
  String get lockWipeLeftRewriteUnknown;

  /// No description provided for @lockWipeLeftSpeechModelUnknown.
  ///
  /// In en, this message translates to:
  /// **'The speech model could not be checked — this device did not answer where it is stored.'**
  String get lockWipeLeftSpeechModelUnknown;

  /// No description provided for @lockWipeLeftTranslationsUnknown.
  ///
  /// In en, this message translates to:
  /// **'The translation models could not be checked — this device did not answer where they are stored.'**
  String get lockWipeLeftTranslationsUnknown;

  /// No description provided for @lockWipeLeftNetwork.
  ///
  /// In en, this message translates to:
  /// **'The network side did not confirm it stopped — the tunnel or the node may still be running until this app is closed.'**
  String get lockWipeLeftNetwork;

  /// No description provided for @lockWipeLeftTranslations.
  ///
  /// In en, this message translates to:
  /// **'The downloaded translation languages could not be deleted, and their names are still on this device.'**
  String get lockWipeLeftTranslations;

  /// No description provided for @lockWipeLeftRest.
  ///
  /// In en, this message translates to:
  /// **'Everything else was destroyed. Try again — if it keeps failing, something else on this computer is holding on to it, such as a backup tool or a read-only disk.'**
  String get lockWipeLeftRest;

  /// No description provided for @lockWipeMissingPlan.
  ///
  /// In en, this message translates to:
  /// **'xVeil could not find the deletion plan and cannot resume this attempt. Some data may remain on this device. Quit xVeil completely and reopen it. If the profile is available, check it and confirm deletion again.'**
  String get lockWipeMissingPlan;

  /// No description provided for @lockWipeStopped.
  ///
  /// In en, this message translates to:
  /// **'The deletion stopped partway through, so some of your data may still be on this device. Try again.'**
  String get lockWipeStopped;

  /// No description provided for @lockWipeRetry.
  ///
  /// In en, this message translates to:
  /// **'Try again'**
  String get lockWipeRetry;

  /// No description provided for @navChats.
  ///
  /// In en, this message translates to:
  /// **'Chats'**
  String get navChats;

  /// No description provided for @navCommunities.
  ///
  /// In en, this message translates to:
  /// **'Communities'**
  String get navCommunities;

  /// No description provided for @navFeed.
  ///
  /// In en, this message translates to:
  /// **'Feed'**
  String get navFeed;

  /// No description provided for @navNetwork.
  ///
  /// In en, this message translates to:
  /// **'Network'**
  String get navNetwork;

  /// No description provided for @navHelp.
  ///
  /// In en, this message translates to:
  /// **'Help'**
  String get navHelp;

  /// No description provided for @helpIntro.
  ///
  /// In en, this message translates to:
  /// **'Short answers to the questions this app raises. Nothing here needs any technical knowledge.'**
  String get helpIntro;

  /// No description provided for @helpWhatTitle.
  ///
  /// In en, this message translates to:
  /// **'What is this?'**
  String get helpWhatTitle;

  /// No description provided for @helpWhatBody.
  ///
  /// In en, this message translates to:
  /// **'A messenger with no company behind it. There is no server that keeps your messages, no account, and nobody asked for your phone number or your email — because there is nowhere to send them.\n\nYour messages travel straight to the person you are writing to, or are passed along by other people\'s copies of this app until they arrive. They are locked on your device and unlocked on theirs, and nobody in between can read them.\n\nThat has one consequence worth knowing up front: since nobody is keeping anything for you, nobody can give it back to you either. What is on your devices is what exists.'**
  String get helpWhatBody;

  /// No description provided for @helpIdentityTitle.
  ///
  /// In en, this message translates to:
  /// **'Who am I here?'**
  String get helpIdentityTitle;

  /// No description provided for @helpIdentityBody.
  ///
  /// In en, this message translates to:
  /// **'When you first started the app it made you an identity — a long string of characters that is your address in this network. You can give it a name for yourself; other people see the name they gave you.\n\nYou also chose a password. It does not unlock an account somewhere: it unlocks the storage on THIS device. Nobody can reset it, because nobody else has it.\n\nIf you were offered a recovery phrase, write it on paper and keep it somewhere safe. It is the only way to be the same person again on a new device.'**
  String get helpIdentityBody;

  /// No description provided for @helpContactsTitle.
  ///
  /// In en, this message translates to:
  /// **'How do I add somebody?'**
  String get helpContactsTitle;

  /// No description provided for @helpContactsBody.
  ///
  /// In en, this message translates to:
  /// **'Menu → Add contact. You get a link (and a QR code). Send it to the person any way you like — another messenger, a photo of the screen, a note on paper.\n\nWhen they open it, they can write to you. You will see the request and decide whether to accept.\n\nA link is an invitation, not a phone number: you can make a new one whenever you like, and an old one you never used harms nothing.'**
  String get helpContactsBody;

  /// No description provided for @helpOfflineTitle.
  ///
  /// In en, this message translates to:
  /// **'It says offline, or nothing is being delivered'**
  String get helpOfflineTitle;

  /// No description provided for @helpOfflineBody.
  ///
  /// In en, this message translates to:
  /// **'The app needs at least one other node to reach the rest of the network. If it finds none, a grey strip appears at the top and your messages wait — they are not lost, and they go out as soon as there is a route.\n\nThe usual reasons:\n\n• You are on a network that blocks a lot — hotel or corporate Wi-Fi. Mobile data usually works.\n• Your phone put the app to sleep. Open it and give it a moment.\n• You switched off the shared entry nodes and have not added any of your own. Then the strip says so in red, and Network is where you turn them back on.\n\nThe person you are writing to also has to be reachable at some point. A message to somebody whose phone is off waits for them.'**
  String get helpOfflineBody;

  /// No description provided for @helpCallsTitle.
  ///
  /// In en, this message translates to:
  /// **'Calls'**
  String get helpCallsTitle;

  /// No description provided for @helpCallsBody.
  ///
  /// In en, this message translates to:
  /// **'Voice and video, in the same window as the chat. Both sides need to be online at the same time — there is nothing in between to hold a call for later.\n\nA call that nobody answered leaves a line in the conversation, so you can see somebody tried.\n\nIf a call will not connect, it is almost always the same reason as messages not arriving: no route to the other side right now.'**
  String get helpCallsBody;

  /// No description provided for @helpFilesTitle.
  ///
  /// In en, this message translates to:
  /// **'Files and shared folders'**
  String get helpFilesTitle;

  /// No description provided for @helpFilesBody.
  ///
  /// In en, this message translates to:
  /// **'You can send a file in a chat like a message. Large ones travel in pieces and continue where they left off, so a lost connection is not a lost file.\n\nA shared folder is a folder on YOUR device that you let particular people read. There is no cloud behind it: while your device is off, nobody can fetch anything from it.\n\nA link to a folder can be withdrawn. After that it stops working, even for somebody who saved it.'**
  String get helpFilesBody;

  /// No description provided for @helpIdentitiesTitle.
  ///
  /// In en, this message translates to:
  /// **'Several identities, several devices'**
  String get helpIdentitiesTitle;

  /// No description provided for @helpIdentitiesBody.
  ///
  /// In en, this message translates to:
  /// **'You can have more than one identity in the app — separate names, separate contacts, separate storage. They do not know about each other, and nobody can tell from the outside that they belong to one person.\n\nYou can also link a second device to the same identity: a phone and a computer, say. They pass messages to each other so both are up to date.\n\nSwitching identity switches everything at once — chats, files, settings. Look at the name at the top if you are unsure which one you are writing from.'**
  String get helpIdentitiesBody;

  /// No description provided for @helpPrivacyTitle.
  ///
  /// In en, this message translates to:
  /// **'What the privacy settings actually do'**
  String get helpPrivacyTitle;

  /// No description provided for @helpPrivacyBody.
  ///
  /// In en, this message translates to:
  /// **'Anonymous routing sends your traffic through several other nodes, so the person you are writing to does not learn your address and neither does anybody watching. It is slower. There is a strip at the top of the screen when it is on.\n\nDirect connection (P2P) is the opposite trade: fast, and the other side learns your address. It is per contact and per identity.\n\nDisappearing messages remove a message from both sides after the time you set. It is a convenience, not a guarantee: somebody who wants to keep what you sent can always photograph the screen.'**
  String get helpPrivacyBody;

  /// No description provided for @helpLossTitle.
  ///
  /// In en, this message translates to:
  /// **'If you lose the device or forget the password'**
  String get helpLossTitle;

  /// No description provided for @helpLossBody.
  ///
  /// In en, this message translates to:
  /// **'There is no recovery. Not by us, not by anybody — the password is not stored anywhere and there is no account to reset.\n\nWhat protects you is preparation: write the recovery phrase on paper, and link a second device while you still can. A second device holds the same identity, so losing one is an inconvenience rather than an ending.\n\nThis is the price of the thing that makes the app worth using: if we could give your messages back to you, we could give them to somebody else too.'**
  String get helpLossBody;

  /// No description provided for @helpStuckTitle.
  ///
  /// In en, this message translates to:
  /// **'Something is not working'**
  String get helpStuckTitle;

  /// No description provided for @helpStuckBody.
  ///
  /// In en, this message translates to:
  /// **'Start with Network. It says in words whether the node is running, how many other nodes you are connected to, and what is wrong if something is.\n\nIf there are zero nodes, look at the strip at the top of the screen — it says whether nothing was found or whether the way in is switched off.\n\nIf a message will not go out, it is waiting rather than lost. It leaves when a route appears.'**
  String get helpStuckBody;

  /// No description provided for @helpGoNetwork.
  ///
  /// In en, this message translates to:
  /// **'Whether the node is running, and who you are connected to'**
  String get helpGoNetwork;

  /// No description provided for @helpGoSettings.
  ///
  /// In en, this message translates to:
  /// **'Passwords, privacy, notifications and appearance'**
  String get helpGoSettings;

  /// No description provided for @navSettings.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get navSettings;

  /// No description provided for @navCalls.
  ///
  /// In en, this message translates to:
  /// **'Calls'**
  String get navCalls;

  /// No description provided for @callLogEmpty.
  ///
  /// In en, this message translates to:
  /// **'No calls yet'**
  String get callLogEmpty;

  /// No description provided for @callLogLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not load call history'**
  String get callLogLoadFailed;

  /// No description provided for @callLogEmptyHint.
  ///
  /// In en, this message translates to:
  /// **'Calls you make and receive on any of your devices will appear here'**
  String get callLogEmptyHint;

  /// No description provided for @callOutcomeMissed.
  ///
  /// In en, this message translates to:
  /// **'Missed'**
  String get callOutcomeMissed;

  /// No description provided for @callKindVoice.
  ///
  /// In en, this message translates to:
  /// **'Voice call'**
  String get callKindVoice;

  /// No description provided for @callKindVideo.
  ///
  /// In en, this message translates to:
  /// **'Video call'**
  String get callKindVideo;

  /// No description provided for @callOutcomeCompleted.
  ///
  /// In en, this message translates to:
  /// **'Call,'**
  String get callOutcomeCompleted;

  /// No description provided for @callOutcomeAnsweredElsewhere.
  ///
  /// In en, this message translates to:
  /// **'Answered on another device'**
  String get callOutcomeAnsweredElsewhere;

  /// No description provided for @callOutcomeDeclined.
  ///
  /// In en, this message translates to:
  /// **'Declined'**
  String get callOutcomeDeclined;

  /// No description provided for @callOutcomeCancelled.
  ///
  /// In en, this message translates to:
  /// **'Cancelled'**
  String get callOutcomeCancelled;

  /// No description provided for @callOutcomeBusy.
  ///
  /// In en, this message translates to:
  /// **'Busy'**
  String get callOutcomeBusy;

  /// No description provided for @callOutcomeFailed.
  ///
  /// In en, this message translates to:
  /// **'Failed'**
  String get callOutcomeFailed;

  /// No description provided for @spaceCreateTitle.
  ///
  /// In en, this message translates to:
  /// **'New community'**
  String get spaceCreateTitle;

  /// No description provided for @spaceCreateAction.
  ///
  /// In en, this message translates to:
  /// **'Create'**
  String get spaceCreateAction;

  /// No description provided for @spaceNameHint.
  ///
  /// In en, this message translates to:
  /// **'Community name'**
  String get spaceNameHint;

  /// No description provided for @spaceDescriptionLabel.
  ///
  /// In en, this message translates to:
  /// **'Description'**
  String get spaceDescriptionLabel;

  /// No description provided for @spaceDescriptionHint.
  ///
  /// In en, this message translates to:
  /// **'What this community is for'**
  String get spaceDescriptionHint;

  /// No description provided for @spaceDescriptionEditTitle.
  ///
  /// In en, this message translates to:
  /// **'Edit description'**
  String get spaceDescriptionEditTitle;

  /// No description provided for @spaceProfileMediaTitle.
  ///
  /// In en, this message translates to:
  /// **'Community images'**
  String get spaceProfileMediaTitle;

  /// No description provided for @spaceProfileMediaEmpty.
  ///
  /// In en, this message translates to:
  /// **'No avatar or cover yet'**
  String get spaceProfileMediaEmpty;

  /// No description provided for @spaceProfileMediaSet.
  ///
  /// In en, this message translates to:
  /// **'Avatar and cover are shared with members'**
  String get spaceProfileMediaSet;

  /// No description provided for @spaceAvatarChange.
  ///
  /// In en, this message translates to:
  /// **'Change avatar'**
  String get spaceAvatarChange;

  /// No description provided for @spaceCoverChange.
  ///
  /// In en, this message translates to:
  /// **'Change cover'**
  String get spaceCoverChange;

  /// No description provided for @spaceProfileMediaClear.
  ///
  /// In en, this message translates to:
  /// **'Remove images'**
  String get spaceProfileMediaClear;

  /// No description provided for @spaceDescriptionSave.
  ///
  /// In en, this message translates to:
  /// **'Save description'**
  String get spaceDescriptionSave;

  /// No description provided for @spaceVisibilityLabel.
  ///
  /// In en, this message translates to:
  /// **'Visibility'**
  String get spaceVisibilityLabel;

  /// No description provided for @spaceVisibilityPublic.
  ///
  /// In en, this message translates to:
  /// **'Public'**
  String get spaceVisibilityPublic;

  /// No description provided for @spaceVisibilityPrivate.
  ///
  /// In en, this message translates to:
  /// **'Private'**
  String get spaceVisibilityPrivate;

  /// No description provided for @spaceVisibilitySecret.
  ///
  /// In en, this message translates to:
  /// **'Secret'**
  String get spaceVisibilitySecret;

  /// No description provided for @spaceVisibilityPublicHint.
  ///
  /// In en, this message translates to:
  /// **'Posts can be shared publicly.'**
  String get spaceVisibilityPublicHint;

  /// No description provided for @spaceSearchListing.
  ///
  /// In en, this message translates to:
  /// **'List in public search'**
  String get spaceSearchListing;

  /// No description provided for @spaceSearchConsent.
  ///
  /// In en, this message translates to:
  /// **'Other nodes can share the profile, public feed and a link to join without approval. You cannot change this setting after creation.'**
  String get spaceSearchConsent;

  /// No description provided for @spaceActionAppointed.
  ///
  /// In en, this message translates to:
  /// **'Appointed a successor'**
  String get spaceActionAppointed;

  /// No description provided for @spaceActionRevoked.
  ///
  /// In en, this message translates to:
  /// **'Revoked the appointment'**
  String get spaceActionRevoked;

  /// No description provided for @spaceActionApproved.
  ///
  /// In en, this message translates to:
  /// **'Approved succession'**
  String get spaceActionApproved;

  /// No description provided for @spaceContinuity.
  ///
  /// In en, this message translates to:
  /// **'Community continuity'**
  String get spaceContinuity;

  /// No description provided for @spaceSuccessionHint.
  ///
  /// In en, this message translates to:
  /// **'Both trusted members must approve before the successor takes ownership. They can do this even while the owner is online. In public search, proof of transfer includes signer IDs and control log references.'**
  String get spaceSuccessionHint;

  /// No description provided for @spaceSuccessor.
  ///
  /// In en, this message translates to:
  /// **'Successor'**
  String get spaceSuccessor;

  /// No description provided for @spaceWitness.
  ///
  /// In en, this message translates to:
  /// **'Trusted member'**
  String get spaceWitness;

  /// No description provided for @spaceAppoint.
  ///
  /// In en, this message translates to:
  /// **'Appoint successor'**
  String get spaceAppoint;

  /// No description provided for @spaceCancelPlan.
  ///
  /// In en, this message translates to:
  /// **'Revoke appointment'**
  String get spaceCancelPlan;

  /// No description provided for @spaceApprovePlan.
  ///
  /// In en, this message translates to:
  /// **'Approve transfer'**
  String get spaceApprovePlan;

  /// No description provided for @spaceClaimPlan.
  ///
  /// In en, this message translates to:
  /// **'Take ownership'**
  String get spaceClaimPlan;

  /// No description provided for @spaceFork.
  ///
  /// In en, this message translates to:
  /// **'Create continuation'**
  String get spaceFork;

  /// No description provided for @spaceForkHint.
  ///
  /// In en, this message translates to:
  /// **'Create a separate private community with a link to the original. Members, messages and files stay in the original.'**
  String get spaceForkHint;

  /// No description provided for @spaceOrigin.
  ///
  /// In en, this message translates to:
  /// **'Original community'**
  String get spaceOrigin;

  /// No description provided for @spacePlanMissing.
  ///
  /// In en, this message translates to:
  /// **'No successor appointed. The owner needs three other members to set up succession.'**
  String get spacePlanMissing;

  /// No description provided for @spaceChannelList.
  ///
  /// In en, this message translates to:
  /// **'List channel in search'**
  String get spaceChannelList;

  /// No description provided for @spaceChannelUnlist.
  ///
  /// In en, this message translates to:
  /// **'Remove channel from search'**
  String get spaceChannelUnlist;

  /// No description provided for @spaceChannelListHint.
  ///
  /// In en, this message translates to:
  /// **'Anyone can find the community by this channel name. Subscribers and members may share up to 8 signed names. Channel messages remain members-only.'**
  String get spaceChannelListHint;

  /// No description provided for @spaceChannelUnlistHint.
  ///
  /// In en, this message translates to:
  /// **'This device will publish a withdrawal. Other nodes may continue sharing the old listing for up to seven days.'**
  String get spaceChannelUnlistHint;

  /// No description provided for @spaceChannelListingFailed.
  ///
  /// In en, this message translates to:
  /// **'Channel created. Could not save the search setting. Check the name and the 8-channel limit.'**
  String get spaceChannelListingFailed;

  /// No description provided for @spaceChannelListed.
  ///
  /// In en, this message translates to:
  /// **'The channel name will appear once the listing spreads.'**
  String get spaceChannelListed;

  /// No description provided for @spaceChannelUnlisted.
  ///
  /// In en, this message translates to:
  /// **'This device stopped listing the name.'**
  String get spaceChannelUnlisted;

  /// No description provided for @spaceChannelMatches.
  ///
  /// In en, this message translates to:
  /// **'Matching channels — {names}. Join the community to read them.'**
  String spaceChannelMatches(String names);

  /// No description provided for @spaceSingleSource.
  ///
  /// In en, this message translates to:
  /// **'One source. The feed may be unavailable while it is offline.'**
  String get spaceSingleSource;

  /// No description provided for @spaceSearchEnabled.
  ///
  /// In en, this message translates to:
  /// **'Search is on. Use a channel’s menu to list its name.'**
  String get spaceSearchEnabled;

  /// No description provided for @spaceSearchDisabled.
  ///
  /// In en, this message translates to:
  /// **'Search was disabled at creation. Share a link or invitation.'**
  String get spaceSearchDisabled;

  /// No description provided for @spaceVisibilityPrivateHint.
  ///
  /// In en, this message translates to:
  /// **'Membership is by invitation and community content is encrypted for current members.'**
  String get spaceVisibilityPrivateHint;

  /// No description provided for @spaceVisibilitySecretHint.
  ///
  /// In en, this message translates to:
  /// **'Invitations hide the community name; content is encrypted and the community is never searchable.'**
  String get spaceVisibilitySecretHint;

  /// No description provided for @spaceEmpty.
  ///
  /// In en, this message translates to:
  /// **'No communities yet'**
  String get spaceEmpty;

  /// No description provided for @spaceOperationFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not update the community. Check the network and try again.'**
  String get spaceOperationFailed;

  /// No description provided for @spaceChannelsEmpty.
  ///
  /// In en, this message translates to:
  /// **'No channels in this community'**
  String get spaceChannelsEmpty;

  /// No description provided for @spaceChannelCreateTitle.
  ///
  /// In en, this message translates to:
  /// **'New channel'**
  String get spaceChannelCreateTitle;

  /// No description provided for @spaceChannelNameHint.
  ///
  /// In en, this message translates to:
  /// **'Channel name'**
  String get spaceChannelNameHint;

  /// No description provided for @spaceChannelDescriptionHint.
  ///
  /// In en, this message translates to:
  /// **'Description (optional)'**
  String get spaceChannelDescriptionHint;

  /// No description provided for @spaceChannelKind.
  ///
  /// In en, this message translates to:
  /// **'Channel type'**
  String get spaceChannelKind;

  /// No description provided for @spaceChannelText.
  ///
  /// In en, this message translates to:
  /// **'Text channel'**
  String get spaceChannelText;

  /// No description provided for @spaceChannelVoice.
  ///
  /// In en, this message translates to:
  /// **'Voice channel'**
  String get spaceChannelVoice;

  /// No description provided for @spaceChannelCategory.
  ///
  /// In en, this message translates to:
  /// **'Category'**
  String get spaceChannelCategory;

  /// No description provided for @spaceChannelCategoryLabel.
  ///
  /// In en, this message translates to:
  /// **'Place in category'**
  String get spaceChannelCategoryLabel;

  /// No description provided for @spaceChannelNoCategory.
  ///
  /// In en, this message translates to:
  /// **'Community root'**
  String get spaceChannelNoCategory;

  /// No description provided for @spaceChannelAccess.
  ///
  /// In en, this message translates to:
  /// **'Access'**
  String get spaceChannelAccess;

  /// No description provided for @spaceChannelAccessSpace.
  ///
  /// In en, this message translates to:
  /// **'All community members'**
  String get spaceChannelAccessSpace;

  /// No description provided for @spaceChannelAccessRestricted.
  ///
  /// In en, this message translates to:
  /// **'Restricted · admins only initially'**
  String get spaceChannelAccessRestricted;

  /// No description provided for @spaceChannelAccessSecret.
  ///
  /// In en, this message translates to:
  /// **'Secret · admins only initially; NOT hidden yet — same protection as Restricted'**
  String get spaceChannelAccessSecret;

  /// No description provided for @spaceChannelHistory.
  ///
  /// In en, this message translates to:
  /// **'History for new members'**
  String get spaceChannelHistory;

  /// No description provided for @spaceChannelHistoryFromJoin.
  ///
  /// In en, this message translates to:
  /// **'Only from the time they join'**
  String get spaceChannelHistoryFromJoin;

  /// No description provided for @spaceChannelHistoryFull.
  ///
  /// In en, this message translates to:
  /// **'Full channel history'**
  String get spaceChannelHistoryFull;

  /// No description provided for @spaceChannelHistorySinceNow.
  ///
  /// In en, this message translates to:
  /// **'Messages from now on'**
  String get spaceChannelHistorySinceNow;

  /// No description provided for @spaceChannelManage.
  ///
  /// In en, this message translates to:
  /// **'Manage channel'**
  String get spaceChannelManage;

  /// No description provided for @spaceChannelEdit.
  ///
  /// In en, this message translates to:
  /// **'Edit channel'**
  String get spaceChannelEdit;

  /// No description provided for @spaceChannelSave.
  ///
  /// In en, this message translates to:
  /// **'Save channel'**
  String get spaceChannelSave;

  /// No description provided for @spaceChannelArchive.
  ///
  /// In en, this message translates to:
  /// **'Archive channel'**
  String get spaceChannelArchive;

  /// No description provided for @spaceChannelRestore.
  ///
  /// In en, this message translates to:
  /// **'Restore channel'**
  String get spaceChannelRestore;

  /// No description provided for @spaceChannelMakeDefault.
  ///
  /// In en, this message translates to:
  /// **'Make default channel'**
  String get spaceChannelMakeDefault;

  /// No description provided for @spaceChannelArchived.
  ///
  /// In en, this message translates to:
  /// **'Archived'**
  String get spaceChannelArchived;

  /// No description provided for @spaceChannelArchiveCategoryBlocked.
  ///
  /// In en, this message translates to:
  /// **'Move or archive the active channels in this category first.'**
  String get spaceChannelArchiveCategoryBlocked;

  /// No description provided for @spaceVoiceStartFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not start or join this voice session.'**
  String get spaceVoiceStartFailed;

  /// No description provided for @spacePostsTitle.
  ///
  /// In en, this message translates to:
  /// **'Publications'**
  String get spacePostsTitle;

  /// No description provided for @spacePostsEmpty.
  ///
  /// In en, this message translates to:
  /// **'No publications yet'**
  String get spacePostsEmpty;

  /// No description provided for @spacePostCreateTitle.
  ///
  /// In en, this message translates to:
  /// **'New publication'**
  String get spacePostCreateTitle;

  /// No description provided for @spacePostTitleHint.
  ///
  /// In en, this message translates to:
  /// **'Title (optional)'**
  String get spacePostTitleHint;

  /// No description provided for @spacePostBodyHint.
  ///
  /// In en, this message translates to:
  /// **'Share an update with the community…'**
  String get spacePostBodyHint;

  /// No description provided for @spacePostBlocks.
  ///
  /// In en, this message translates to:
  /// **'Blocks'**
  String get spacePostBlocks;

  /// No description provided for @spacePostBlockParagraph.
  ///
  /// In en, this message translates to:
  /// **'Paragraph'**
  String get spacePostBlockParagraph;

  /// No description provided for @spacePostBlockHeading1.
  ///
  /// In en, this message translates to:
  /// **'Large heading'**
  String get spacePostBlockHeading1;

  /// No description provided for @spacePostBlockHeading2.
  ///
  /// In en, this message translates to:
  /// **'Medium heading'**
  String get spacePostBlockHeading2;

  /// No description provided for @spacePostBlockHeading3.
  ///
  /// In en, this message translates to:
  /// **'Small heading'**
  String get spacePostBlockHeading3;

  /// No description provided for @spacePostBlockBulletList.
  ///
  /// In en, this message translates to:
  /// **'Bulleted list'**
  String get spacePostBlockBulletList;

  /// No description provided for @spacePostBlockOrderedList.
  ///
  /// In en, this message translates to:
  /// **'Numbered list'**
  String get spacePostBlockOrderedList;

  /// No description provided for @spacePostBlockCode.
  ///
  /// In en, this message translates to:
  /// **'Code block'**
  String get spacePostBlockCode;

  /// No description provided for @spacePostBlockDivider.
  ///
  /// In en, this message translates to:
  /// **'Divider'**
  String get spacePostBlockDivider;

  /// No description provided for @spacePostPreview.
  ///
  /// In en, this message translates to:
  /// **'Preview publication'**
  String get spacePostPreview;

  /// No description provided for @spacePostContinueEditing.
  ///
  /// In en, this message translates to:
  /// **'Continue editing'**
  String get spacePostContinueEditing;

  /// No description provided for @spacePostPublish.
  ///
  /// In en, this message translates to:
  /// **'Publish'**
  String get spacePostPublish;

  /// No description provided for @spacePostDraftHint.
  ///
  /// In en, this message translates to:
  /// **'Saved encrypted on this device. The draft is not shared until you publish it.'**
  String get spacePostDraftHint;

  /// No description provided for @spacePostDraftWriteFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not save the draft on this device. Try again.'**
  String get spacePostDraftWriteFailed;

  /// No description provided for @spacePostSubmitFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not save the publication. You can try again from this editor.'**
  String get spacePostSubmitFailed;

  /// No description provided for @spacePostDraftCleanupFailed.
  ///
  /// In en, this message translates to:
  /// **'The publication was saved, but its local draft could not be removed.'**
  String get spacePostDraftCleanupFailed;

  /// No description provided for @spacePostSchedule.
  ///
  /// In en, this message translates to:
  /// **'Schedule'**
  String get spacePostSchedule;

  /// No description provided for @spacePostScheduleClear.
  ///
  /// In en, this message translates to:
  /// **'Publish immediately instead'**
  String get spacePostScheduleClear;

  /// No description provided for @spacePostScheduleFuture.
  ///
  /// In en, this message translates to:
  /// **'Choose a time in the future.'**
  String get spacePostScheduleFuture;

  /// No description provided for @spacePostScheduleDeviceHint.
  ///
  /// In en, this message translates to:
  /// **'Encrypted on this device and not shared before publication. If xVeil is closed or locked at that time, it will publish after the next unlock.'**
  String get spacePostScheduleDeviceHint;

  /// No description provided for @spacePostScheduledSuccess.
  ///
  /// In en, this message translates to:
  /// **'Publication scheduled'**
  String get spacePostScheduledSuccess;

  /// No description provided for @spacePostScheduledPublications.
  ///
  /// In en, this message translates to:
  /// **'Scheduled publications'**
  String get spacePostScheduledPublications;

  /// No description provided for @spacePostScheduledFailed.
  ///
  /// In en, this message translates to:
  /// **'Not published. Review it and retry or cancel.'**
  String get spacePostScheduledFailed;

  /// No description provided for @spacePostScheduledReadFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not load scheduled publications.'**
  String get spacePostScheduledReadFailed;

  /// No description provided for @spacePostPublishNow.
  ///
  /// In en, this message translates to:
  /// **'Publish now'**
  String get spacePostPublishNow;

  /// No description provided for @spacePostPublishedNow.
  ///
  /// In en, this message translates to:
  /// **'Publication published'**
  String get spacePostPublishedNow;

  /// No description provided for @spacePostCancelSchedule.
  ///
  /// In en, this message translates to:
  /// **'Cancel schedule'**
  String get spacePostCancelSchedule;

  /// No description provided for @spacePostCancelScheduleTitle.
  ///
  /// In en, this message translates to:
  /// **'Cancel scheduled publication?'**
  String get spacePostCancelScheduleTitle;

  /// No description provided for @spacePostCancelScheduleBody.
  ///
  /// In en, this message translates to:
  /// **'The encrypted local copy of this scheduled publication will be removed.'**
  String get spacePostCancelScheduleBody;

  /// No description provided for @spacePostScheduleCancelled.
  ///
  /// In en, this message translates to:
  /// **'Scheduled publication cancelled'**
  String get spacePostScheduleCancelled;

  /// No description provided for @spacePostMediaAttach.
  ///
  /// In en, this message translates to:
  /// **'Add media or file'**
  String get spacePostMediaAttach;

  /// No description provided for @spacePostMediaRejected.
  ///
  /// In en, this message translates to:
  /// **'Some files couldn\'t be attached'**
  String get spacePostMediaRejected;

  /// No description provided for @spacePostRecordVoice.
  ///
  /// In en, this message translates to:
  /// **'Record voice message'**
  String get spacePostRecordVoice;

  /// No description provided for @spacePostRecordShortVideo.
  ///
  /// In en, this message translates to:
  /// **'Record short video'**
  String get spacePostRecordShortVideo;

  /// No description provided for @spacePostUseRecording.
  ///
  /// In en, this message translates to:
  /// **'Use recording'**
  String get spacePostUseRecording;

  /// No description provided for @spacePostEdit.
  ///
  /// In en, this message translates to:
  /// **'Edit publication'**
  String get spacePostEdit;

  /// No description provided for @spacePostEdited.
  ///
  /// In en, this message translates to:
  /// **'Edited'**
  String get spacePostEdited;

  /// No description provided for @spacePostPin.
  ///
  /// In en, this message translates to:
  /// **'Pin'**
  String get spacePostPin;

  /// No description provided for @spacePostUnpin.
  ///
  /// In en, this message translates to:
  /// **'Unpin'**
  String get spacePostUnpin;

  /// No description provided for @spacePostPinned.
  ///
  /// In en, this message translates to:
  /// **'Pinned'**
  String get spacePostPinned;

  /// No description provided for @spacePostCommentsTitle.
  ///
  /// In en, this message translates to:
  /// **'Comments'**
  String get spacePostCommentsTitle;

  /// No description provided for @spacePostCommentsOpen.
  ///
  /// In en, this message translates to:
  /// **'Open comments'**
  String get spacePostCommentsOpen;

  /// No description provided for @spacePostCommentsEmpty.
  ///
  /// In en, this message translates to:
  /// **'No comments yet'**
  String get spacePostCommentsEmpty;

  /// No description provided for @spacePostCommentsEmptyHint.
  ///
  /// In en, this message translates to:
  /// **'Start a discussion about this publication.'**
  String get spacePostCommentsEmptyHint;

  /// No description provided for @spacePostCommentsCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No comments} one{1 comment} other{{count} comments}}'**
  String spacePostCommentsCount(int count);

  /// No description provided for @spacePostCommentHint.
  ///
  /// In en, this message translates to:
  /// **'Write a comment…'**
  String get spacePostCommentHint;

  /// No description provided for @spacePostCommentSend.
  ///
  /// In en, this message translates to:
  /// **'Send comment'**
  String get spacePostCommentSend;

  /// No description provided for @spacePostCommentReply.
  ///
  /// In en, this message translates to:
  /// **'Reply'**
  String get spacePostCommentReply;

  /// No description provided for @spacePostCommentEdit.
  ///
  /// In en, this message translates to:
  /// **'Edit'**
  String get spacePostCommentEdit;

  /// No description provided for @spacePostCommentEditing.
  ///
  /// In en, this message translates to:
  /// **'Editing comment'**
  String get spacePostCommentEditing;

  /// No description provided for @spacePostCommentCancelEdit.
  ///
  /// In en, this message translates to:
  /// **'Cancel editing'**
  String get spacePostCommentCancelEdit;

  /// No description provided for @spacePostCommentSaveEdit.
  ///
  /// In en, this message translates to:
  /// **'Save changes'**
  String get spacePostCommentSaveEdit;

  /// No description provided for @spacePostCommentEdited.
  ///
  /// In en, this message translates to:
  /// **'edited'**
  String get spacePostCommentEdited;

  /// No description provided for @spacePostCommentEditFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not save the comment changes'**
  String get spacePostCommentEditFailed;

  /// No description provided for @spacePostCommentDelete.
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get spacePostCommentDelete;

  /// No description provided for @spacePostCommentDeleteTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete comment?'**
  String get spacePostCommentDeleteTitle;

  /// No description provided for @spacePostCommentDeleteBody.
  ///
  /// In en, this message translates to:
  /// **'The comment will disappear for members and, if it was public, from the public feed. This cannot be undone.'**
  String get spacePostCommentDeleteBody;

  /// No description provided for @spaceModerationDeleteComment.
  ///
  /// In en, this message translates to:
  /// **'Remove comment'**
  String get spaceModerationDeleteComment;

  /// No description provided for @spacePostCommentBlockAuthor.
  ///
  /// In en, this message translates to:
  /// **'Block author'**
  String get spacePostCommentBlockAuthor;

  /// No description provided for @spacePostCommentBlockAuthorTitle.
  ///
  /// In en, this message translates to:
  /// **'Block this author?'**
  String get spacePostCommentBlockAuthorTitle;

  /// No description provided for @spacePostCommentBlockAuthorBody.
  ///
  /// In en, this message translates to:
  /// **'Their posts, comments, mentions and direct messages will be hidden on this identity. They will not be notified.'**
  String get spacePostCommentBlockAuthorBody;

  /// No description provided for @spacePostCommentParentUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Original comment deleted or hidden'**
  String get spacePostCommentParentUnavailable;

  /// No description provided for @spacePostCommentReplyingTo.
  ///
  /// In en, this message translates to:
  /// **'Replying to {author}'**
  String spacePostCommentReplyingTo(String author);

  /// No description provided for @spacePostCommentCancelReply.
  ///
  /// In en, this message translates to:
  /// **'Cancel reply'**
  String get spacePostCommentCancelReply;

  /// No description provided for @spacePostCommentFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not publish this comment'**
  String get spacePostCommentFailed;

  /// No description provided for @spacePostCommentTooLong.
  ///
  /// In en, this message translates to:
  /// **'The comment is too large to encrypt and send.'**
  String get spacePostCommentTooLong;

  /// No description provided for @spacePostCommentReadOnly.
  ///
  /// In en, this message translates to:
  /// **'This discussion is read-only.'**
  String get spacePostCommentReadOnly;

  /// No description provided for @spacePostCommentPublic.
  ///
  /// In en, this message translates to:
  /// **'Visible in the public feed'**
  String get spacePostCommentPublic;

  /// No description provided for @spacePostCommentPublicHint.
  ///
  /// In en, this message translates to:
  /// **'Creates a separate author-signed public copy. Non-members can read it.'**
  String get spacePostCommentPublicHint;

  /// No description provided for @spacePostPublicReaction.
  ///
  /// In en, this message translates to:
  /// **'Add a public reaction'**
  String get spacePostPublicReaction;

  /// No description provided for @spacePostPublicDiscussionReadOnly.
  ///
  /// In en, this message translates to:
  /// **'Only comments and reactions their authors explicitly made public are shown.'**
  String get spacePostPublicDiscussionReadOnly;

  /// No description provided for @feedPinnedTitle.
  ///
  /// In en, this message translates to:
  /// **'Pinned'**
  String get feedPinnedTitle;

  /// No description provided for @feedRecentTitle.
  ///
  /// In en, this message translates to:
  /// **'Recent'**
  String get feedRecentTitle;

  /// No description provided for @spacePostDelete.
  ///
  /// In en, this message translates to:
  /// **'Delete publication'**
  String get spacePostDelete;

  /// No description provided for @spacePostDeleteTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete this publication?'**
  String get spacePostDeleteTitle;

  /// No description provided for @spacePostDeleteBody.
  ///
  /// In en, this message translates to:
  /// **'A signed tombstone will remove it from the community feed on every synchronized member device. This cannot be undone.'**
  String get spacePostDeleteBody;

  /// No description provided for @spacePostTypePost.
  ///
  /// In en, this message translates to:
  /// **'Post'**
  String get spacePostTypePost;

  /// No description provided for @spacePostTypeArticle.
  ///
  /// In en, this message translates to:
  /// **'Article'**
  String get spacePostTypeArticle;

  /// No description provided for @spacePostTypeVideo.
  ///
  /// In en, this message translates to:
  /// **'Video'**
  String get spacePostTypeVideo;

  /// No description provided for @spacePostTypeShortVideo.
  ///
  /// In en, this message translates to:
  /// **'Short video'**
  String get spacePostTypeShortVideo;

  /// No description provided for @spacePostTypeAudio.
  ///
  /// In en, this message translates to:
  /// **'Audio'**
  String get spacePostTypeAudio;

  /// No description provided for @spacePostTypeVoiceMessage.
  ///
  /// In en, this message translates to:
  /// **'Voice message'**
  String get spacePostTypeVoiceMessage;

  /// No description provided for @spaceFeedEnable.
  ///
  /// In en, this message translates to:
  /// **'Show this community in Feed'**
  String get spaceFeedEnable;

  /// No description provided for @spaceFeedDisable.
  ///
  /// In en, this message translates to:
  /// **'Hide this community from Feed'**
  String get spaceFeedDisable;

  /// No description provided for @spaceSubscriptionSettings.
  ///
  /// In en, this message translates to:
  /// **'Feed and notifications'**
  String get spaceSubscriptionSettings;

  /// No description provided for @spaceFeedSetting.
  ///
  /// In en, this message translates to:
  /// **'Publications in the main Feed'**
  String get spaceFeedSetting;

  /// No description provided for @spaceFeedSettingHint.
  ///
  /// In en, this message translates to:
  /// **'This changes only your combined Feed; you remain a community member.'**
  String get spaceFeedSettingHint;

  /// No description provided for @spaceNotificationsSetting.
  ///
  /// In en, this message translates to:
  /// **'Publication notifications'**
  String get spaceNotificationsSetting;

  /// No description provided for @spaceNotificationsSettingHint.
  ///
  /// In en, this message translates to:
  /// **'Alert on this device when a new community publication arrives.'**
  String get spaceNotificationsSettingHint;

  /// No description provided for @spacePublicReadOnly.
  ///
  /// In en, this message translates to:
  /// **'Public subscription · read-only'**
  String get spacePublicReadOnly;

  /// No description provided for @spacePublicSnapshotStale.
  ///
  /// In en, this message translates to:
  /// **'Showing the last verified snapshot. Refresh needs a reachable verified holder.'**
  String get spacePublicSnapshotStale;

  /// No description provided for @spacePublicUnsubscribe.
  ///
  /// In en, this message translates to:
  /// **'Unsubscribe'**
  String get spacePublicUnsubscribe;

  /// No description provided for @spacePublicUnsubscribeConfirm.
  ///
  /// In en, this message translates to:
  /// **'Remove this public subscription and its offline snapshot from this device?'**
  String get spacePublicUnsubscribeConfirm;

  /// No description provided for @spaceDiscoveryAction.
  ///
  /// In en, this message translates to:
  /// **'Find public communities'**
  String get spaceDiscoveryAction;

  /// No description provided for @spaceDiscoveryTitle.
  ///
  /// In en, this message translates to:
  /// **'Find public communities'**
  String get spaceDiscoveryTitle;

  /// No description provided for @spaceDiscoveryHint.
  ///
  /// In en, this message translates to:
  /// **'Community or channel name, or exact node_id'**
  String get spaceDiscoveryHint;

  /// No description provided for @spaceDiscoveryIdle.
  ///
  /// In en, this message translates to:
  /// **'Enter at least two characters of a community or channel name, or the exact community node_id.'**
  String get spaceDiscoveryIdle;

  /// No description provided for @spaceDiscoverySearching.
  ///
  /// In en, this message translates to:
  /// **'Searching verified public communities'**
  String get spaceDiscoverySearching;

  /// No description provided for @spaceDiscoveryResults.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, one{1 verified community} other{{count} verified communities}}'**
  String spaceDiscoveryResults(int count);

  /// No description provided for @spaceDiscoveryNoVerifiedResults.
  ///
  /// In en, this message translates to:
  /// **'No matching public listings found.'**
  String get spaceDiscoveryNoVerifiedResults;

  /// No description provided for @spaceDiscoveryUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Public discovery is unavailable. Check the connection and try again.'**
  String get spaceDiscoveryUnavailable;

  /// No description provided for @spaceDiscoveryPartialQuorum.
  ///
  /// In en, this message translates to:
  /// **'A matching announcement was found, but it does not yet have enough independent verified holders.'**
  String get spaceDiscoveryPartialQuorum;

  /// No description provided for @spaceDiscoveryPosts.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No publications} one{1 publication} other{{count} publications}}'**
  String spaceDiscoveryPosts(int count);

  /// No description provided for @spaceDiscoverySources.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, one{1 verified source} other{{count} verified sources}}'**
  String spaceDiscoverySources(int count);

  /// No description provided for @spacePublicSubscribe.
  ///
  /// In en, this message translates to:
  /// **'Subscribe'**
  String get spacePublicSubscribe;

  /// No description provided for @spaceCommentNotificationsSetting.
  ///
  /// In en, this message translates to:
  /// **'Discussion notifications'**
  String get spaceCommentNotificationsSetting;

  /// No description provided for @spaceCommentNotificationsSettingHint.
  ///
  /// In en, this message translates to:
  /// **'Choose which new comments alert this device.'**
  String get spaceCommentNotificationsSettingHint;

  /// No description provided for @spaceCommentNotificationsAll.
  ///
  /// In en, this message translates to:
  /// **'All comments'**
  String get spaceCommentNotificationsAll;

  /// No description provided for @spaceCommentNotificationsReplies.
  ///
  /// In en, this message translates to:
  /// **'Replies to me and comments on my posts'**
  String get spaceCommentNotificationsReplies;

  /// No description provided for @spaceCommentNotificationsNone.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get spaceCommentNotificationsNone;

  /// No description provided for @spaceHideRecommendationsSetting.
  ///
  /// In en, this message translates to:
  /// **'Do not recommend this community to me'**
  String get spaceHideRecommendationsSetting;

  /// No description provided for @spaceHideRecommendationsSettingHint.
  ///
  /// In en, this message translates to:
  /// **'Keep this community out of recommendation surfaces on this device.'**
  String get spaceHideRecommendationsSettingHint;

  /// No description provided for @spaceSettingsTitle.
  ///
  /// In en, this message translates to:
  /// **'Members and settings'**
  String get spaceSettingsTitle;

  /// No description provided for @spaceMembersTooltip.
  ///
  /// In en, this message translates to:
  /// **'Members and settings'**
  String get spaceMembersTooltip;

  /// No description provided for @spaceChannelRotateKey.
  ///
  /// In en, this message translates to:
  /// **'Replace the key'**
  String get spaceChannelRotateKey;

  /// No description provided for @spaceChannelRotateKeyHint.
  ///
  /// In en, this message translates to:
  /// **'Same members, new key from now on'**
  String get spaceChannelRotateKeyHint;

  /// No description provided for @spaceChannelRotateKeyDone.
  ///
  /// In en, this message translates to:
  /// **'The channel has a new key'**
  String get spaceChannelRotateKeyDone;

  /// No description provided for @spaceRetentionTitle.
  ///
  /// In en, this message translates to:
  /// **'History retention'**
  String get spaceRetentionTitle;

  /// No description provided for @spaceRetentionSafetyHint.
  ///
  /// In en, this message translates to:
  /// **'Community policy and this device\'s local history are independent.'**
  String get spaceRetentionSafetyHint;

  /// No description provided for @spaceRetentionGlobal.
  ///
  /// In en, this message translates to:
  /// **'Community policy'**
  String get spaceRetentionGlobal;

  /// No description provided for @spaceRetentionGlobalHint.
  ///
  /// In en, this message translates to:
  /// **'Signed by the owner and enforced by every member.'**
  String get spaceRetentionGlobalHint;

  /// No description provided for @spaceRetentionLocal.
  ///
  /// In en, this message translates to:
  /// **'On this device'**
  String get spaceRetentionLocal;

  /// No description provided for @spaceRetentionLocalHint.
  ///
  /// In en, this message translates to:
  /// **'Only hides local history; it never deletes content for other members.'**
  String get spaceRetentionLocalHint;

  /// No description provided for @spaceRetentionMediaOnly.
  ///
  /// In en, this message translates to:
  /// **'Delete only media'**
  String get spaceRetentionMediaOnly;

  /// No description provided for @spaceRetentionMediaOnlyHint.
  ///
  /// In en, this message translates to:
  /// **'Keep message and publication text while expiring attachments after the selected period.'**
  String get spaceRetentionMediaOnlyHint;

  /// No description provided for @spaceRetentionMediaExpired.
  ///
  /// In en, this message translates to:
  /// **'Media removed by the retention policy'**
  String get spaceRetentionMediaExpired;

  /// No description provided for @spaceActiveTitle.
  ///
  /// In en, this message translates to:
  /// **'Community is active'**
  String get spaceActiveTitle;

  /// No description provided for @spaceActiveHint.
  ///
  /// In en, this message translates to:
  /// **'Members can publish, write in channels, and join voice rooms.'**
  String get spaceActiveHint;

  /// No description provided for @spaceArchivedTitle.
  ///
  /// In en, this message translates to:
  /// **'Community is archived'**
  String get spaceArchivedTitle;

  /// No description provided for @spaceArchivedHint.
  ///
  /// In en, this message translates to:
  /// **'History remains readable, but messages, posts, reactions, voice rooms, and settings are read-only.'**
  String get spaceArchivedHint;

  /// No description provided for @spaceDeletedTitle.
  ///
  /// In en, this message translates to:
  /// **'Community is awaiting deletion'**
  String get spaceDeletedTitle;

  /// No description provided for @spaceDeletedHint.
  ///
  /// In en, this message translates to:
  /// **'Content is hidden and all activity is stopped. The owner can restore the community until the recovery period ends.'**
  String get spaceDeletedHint;

  /// No description provided for @spaceDeleteTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete community?'**
  String get spaceDeleteTitle;

  /// No description provided for @spaceDeleteConfirm.
  ///
  /// In en, this message translates to:
  /// **'The community will be recoverable for 7 days. After that, encrypted local copies are purged in the background and old snapshots cannot restore them.'**
  String get spaceDeleteConfirm;

  /// No description provided for @spaceDeleteAction.
  ///
  /// In en, this message translates to:
  /// **'Delete community'**
  String get spaceDeleteAction;

  /// No description provided for @spaceDeleteHint.
  ///
  /// In en, this message translates to:
  /// **'Starts a 7-day recovery period before physical cleanup.'**
  String get spaceDeleteHint;

  /// No description provided for @spaceRecoveryUntil.
  ///
  /// In en, this message translates to:
  /// **'Recovery is available until {date}'**
  String spaceRecoveryUntil(String date);

  /// No description provided for @spaceArchiveTitle.
  ///
  /// In en, this message translates to:
  /// **'Archive community?'**
  String get spaceArchiveTitle;

  /// No description provided for @spaceArchiveConfirm.
  ///
  /// In en, this message translates to:
  /// **'This creates an owner-signed boundary and makes the community read-only on every device. You can restore it later.'**
  String get spaceArchiveConfirm;

  /// No description provided for @spaceArchiveAction.
  ///
  /// In en, this message translates to:
  /// **'Archive'**
  String get spaceArchiveAction;

  /// No description provided for @spaceRestoreTitle.
  ///
  /// In en, this message translates to:
  /// **'Restore community?'**
  String get spaceRestoreTitle;

  /// No description provided for @spaceRestoreConfirm.
  ///
  /// In en, this message translates to:
  /// **'New content will start in a fresh signed lifecycle epoch. Archived history remains available.'**
  String get spaceRestoreConfirm;

  /// No description provided for @spaceRestoreAction.
  ///
  /// In en, this message translates to:
  /// **'Restore'**
  String get spaceRestoreAction;

  /// No description provided for @spaceMembers.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 member} other{{count} members}}'**
  String spaceMembers(int count);

  /// No description provided for @spaceMemberAdd.
  ///
  /// In en, this message translates to:
  /// **'Invite member'**
  String get spaceMemberAdd;

  /// No description provided for @spaceNoContactsToAdd.
  ///
  /// In en, this message translates to:
  /// **'All accepted contacts are already members'**
  String get spaceNoContactsToAdd;

  /// No description provided for @spaceInviteSent.
  ///
  /// In en, this message translates to:
  /// **'Invitation sent. Membership and keys stay private until they accept.'**
  String get spaceInviteSent;

  /// No description provided for @spaceInvitesTitle.
  ///
  /// In en, this message translates to:
  /// **'Invitations'**
  String get spaceInvitesTitle;

  /// No description provided for @spaceSecretInviteTitle.
  ///
  /// In en, this message translates to:
  /// **'Secret community'**
  String get spaceSecretInviteTitle;

  /// No description provided for @spaceInviteFrom.
  ///
  /// In en, this message translates to:
  /// **'From {peer}'**
  String spaceInviteFrom(String peer);

  /// No description provided for @spaceInviteAccept.
  ///
  /// In en, this message translates to:
  /// **'Accept'**
  String get spaceInviteAccept;

  /// No description provided for @spaceInviteDecline.
  ///
  /// In en, this message translates to:
  /// **'Decline'**
  String get spaceInviteDecline;

  /// No description provided for @spaceInviteJoining.
  ///
  /// In en, this message translates to:
  /// **'Accepted · waiting for verified membership'**
  String get spaceInviteJoining;

  /// No description provided for @spaceJoinAction.
  ///
  /// In en, this message translates to:
  /// **'Join with link'**
  String get spaceJoinAction;

  /// No description provided for @spaceJoinDialogTitle.
  ///
  /// In en, this message translates to:
  /// **'Join a community'**
  String get spaceJoinDialogTitle;

  /// No description provided for @spaceJoinCodeHint.
  ///
  /// In en, this message translates to:
  /// **'Paste an xveil://space link'**
  String get spaceJoinCodeHint;

  /// No description provided for @spaceJoinSafetyHint.
  ///
  /// In en, this message translates to:
  /// **'Public communities do not require approval. A community administrator must be online to complete the connection.'**
  String get spaceJoinSafetyHint;

  /// No description provided for @spaceJoinRequestSent.
  ///
  /// In en, this message translates to:
  /// **'Connecting to the community. It will appear in your list automatically.'**
  String get spaceJoinRequestSent;

  /// No description provided for @spaceJoinRequestsTitle.
  ///
  /// In en, this message translates to:
  /// **'Community connections'**
  String get spaceJoinRequestsTitle;

  /// No description provided for @spaceJoinRequestFrom.
  ///
  /// In en, this message translates to:
  /// **'{peer} is connecting'**
  String spaceJoinRequestFrom(String peer);

  /// No description provided for @spaceJoinRequestPending.
  ///
  /// In en, this message translates to:
  /// **'Connecting to the community'**
  String get spaceJoinRequestPending;

  /// No description provided for @spaceJoinRequestApproved.
  ///
  /// In en, this message translates to:
  /// **'Receiving community data'**
  String get spaceJoinRequestApproved;

  /// No description provided for @spaceJoinRequestDeclined.
  ///
  /// In en, this message translates to:
  /// **'Declined'**
  String get spaceJoinRequestDeclined;

  /// No description provided for @spaceMembershipStatusTitle.
  ///
  /// In en, this message translates to:
  /// **'Membership status'**
  String get spaceMembershipStatusTitle;

  /// No description provided for @spaceMembershipPending.
  ///
  /// In en, this message translates to:
  /// **'Membership pending'**
  String get spaceMembershipPending;

  /// No description provided for @spaceMembershipActive.
  ///
  /// In en, this message translates to:
  /// **'Active member'**
  String get spaceMembershipActive;

  /// No description provided for @spaceMembershipSuspended.
  ///
  /// In en, this message translates to:
  /// **'Membership suspended'**
  String get spaceMembershipSuspended;

  /// No description provided for @spaceMembershipSuspendedUntil.
  ///
  /// In en, this message translates to:
  /// **'Membership suspended until {until}'**
  String spaceMembershipSuspendedUntil(String until);

  /// No description provided for @spaceMembershipLeft.
  ///
  /// In en, this message translates to:
  /// **'No longer a member'**
  String get spaceMembershipLeft;

  /// No description provided for @spaceMembershipBanned.
  ///
  /// In en, this message translates to:
  /// **'Membership banned'**
  String get spaceMembershipBanned;

  /// No description provided for @spaceJoinDismiss.
  ///
  /// In en, this message translates to:
  /// **'Dismiss'**
  String get spaceJoinDismiss;

  /// No description provided for @spaceJoinRetry.
  ///
  /// In en, this message translates to:
  /// **'Retry connection'**
  String get spaceJoinRetry;

  /// No description provided for @spaceJoinLinkTitle.
  ///
  /// In en, this message translates to:
  /// **'Public join link'**
  String get spaceJoinLinkTitle;

  /// No description provided for @spaceJoinLinkHint.
  ///
  /// In en, this message translates to:
  /// **'Anyone with this link can join without approval. You can revoke it. An administrator must be online to complete the connection.'**
  String get spaceJoinLinkHint;

  /// No description provided for @spaceJoinLinkCreate.
  ///
  /// In en, this message translates to:
  /// **'Create link'**
  String get spaceJoinLinkCreate;

  /// No description provided for @spaceJoinLinkCopy.
  ///
  /// In en, this message translates to:
  /// **'Copy link'**
  String get spaceJoinLinkCopy;

  /// No description provided for @spaceJoinLinkRevoke.
  ///
  /// In en, this message translates to:
  /// **'Revoke link'**
  String get spaceJoinLinkRevoke;

  /// No description provided for @spaceJoinLinkCopied.
  ///
  /// In en, this message translates to:
  /// **'Join link copied'**
  String get spaceJoinLinkCopied;

  /// No description provided for @spaceJoinLinkRevoked.
  ///
  /// In en, this message translates to:
  /// **'Join link revoked'**
  String get spaceJoinLinkRevoked;

  /// No description provided for @spaceRecommendationsTitle.
  ///
  /// In en, this message translates to:
  /// **'Recommendations'**
  String get spaceRecommendationsTitle;

  /// No description provided for @spaceRecommendationsHint.
  ///
  /// In en, this message translates to:
  /// **'Create a signed public campaign. Members can then recommend this community only to contacts they explicitly select.'**
  String get spaceRecommendationsHint;

  /// No description provided for @spaceRecommendationCreate.
  ///
  /// In en, this message translates to:
  /// **'Create campaign'**
  String get spaceRecommendationCreate;

  /// No description provided for @spaceRecommendationTextHint.
  ///
  /// In en, this message translates to:
  /// **'What members may send with the community card'**
  String get spaceRecommendationTextHint;

  /// No description provided for @spaceRecommendationShare.
  ///
  /// In en, this message translates to:
  /// **'Recommend community'**
  String get spaceRecommendationShare;

  /// No description provided for @spaceRecommendationSelectCampaign.
  ///
  /// In en, this message translates to:
  /// **'Choose a campaign'**
  String get spaceRecommendationSelectCampaign;

  /// No description provided for @spaceRecommendationSelectContact.
  ///
  /// In en, this message translates to:
  /// **'Choose a recipient'**
  String get spaceRecommendationSelectContact;

  /// No description provided for @spaceRecommendationRevoke.
  ///
  /// In en, this message translates to:
  /// **'Revoke campaign'**
  String get spaceRecommendationRevoke;

  /// No description provided for @spaceRecommendationSent.
  ///
  /// In en, this message translates to:
  /// **'Recommendation sent'**
  String get spaceRecommendationSent;

  /// No description provided for @spaceRecommendationDuplicate.
  ///
  /// In en, this message translates to:
  /// **'This campaign was already sent to that contact'**
  String get spaceRecommendationDuplicate;

  /// No description provided for @spaceRecommendationRateLimited.
  ///
  /// In en, this message translates to:
  /// **'Recommendation limit reached. Try again later.'**
  String get spaceRecommendationRateLimited;

  /// No description provided for @spaceRecommendationAlreadyMember.
  ///
  /// In en, this message translates to:
  /// **'This contact is already a member'**
  String get spaceRecommendationAlreadyMember;

  /// No description provided for @spaceRecommendationEmpty.
  ///
  /// In en, this message translates to:
  /// **'No active recommendation campaigns'**
  String get spaceRecommendationEmpty;

  /// No description provided for @spaceRecommendationReceive.
  ///
  /// In en, this message translates to:
  /// **'Community recommendations'**
  String get spaceRecommendationReceive;

  /// No description provided for @spaceRecommendationReceiveHint.
  ///
  /// In en, this message translates to:
  /// **'Allow accepted contacts to send community cards. Turning this off silently discards new recommendations.'**
  String get spaceRecommendationReceiveHint;

  /// No description provided for @spaceRecommendationPolicyEnabled.
  ///
  /// In en, this message translates to:
  /// **'Allow community recommendations'**
  String get spaceRecommendationPolicyEnabled;

  /// No description provided for @spaceRecommendationPolicyDisabled.
  ///
  /// In en, this message translates to:
  /// **'Community recommendations disabled'**
  String get spaceRecommendationPolicyDisabled;

  /// No description provided for @spaceRecommendationPolicyHint.
  ///
  /// In en, this message translates to:
  /// **'Signed community-wide setting. Anti-spam limits remain fixed and cannot be weakened.'**
  String get spaceRecommendationPolicyHint;

  /// No description provided for @spaceRecommendationSentAuditTitle.
  ///
  /// In en, this message translates to:
  /// **'Sent recommendations'**
  String get spaceRecommendationSentAuditTitle;

  /// No description provided for @spaceRecommendationSentAuditHint.
  ///
  /// In en, this message translates to:
  /// **'Local encrypted audit. Revoke removes the selected card from both sides.'**
  String get spaceRecommendationSentAuditHint;

  /// No description provided for @spaceRecommendationSentAuditEmpty.
  ///
  /// In en, this message translates to:
  /// **'No recommendations sent from this device'**
  String get spaceRecommendationSentAuditEmpty;

  /// No description provided for @spaceRecommendationSentTo.
  ///
  /// In en, this message translates to:
  /// **'Sent to {recipient}'**
  String spaceRecommendationSentTo(String recipient);

  /// No description provided for @spaceRecommendationSentRevoked.
  ///
  /// In en, this message translates to:
  /// **'revoked'**
  String get spaceRecommendationSentRevoked;

  /// No description provided for @spaceRecommendationSentRevoke.
  ///
  /// In en, this message translates to:
  /// **'Revoke sent recommendation'**
  String get spaceRecommendationSentRevoke;

  /// No description provided for @spacePolicyAuditRecommendations.
  ///
  /// In en, this message translates to:
  /// **'Recommendation policy'**
  String get spacePolicyAuditRecommendations;

  /// No description provided for @spaceRoleLabel.
  ///
  /// In en, this message translates to:
  /// **'Community role'**
  String get spaceRoleLabel;

  /// No description provided for @spaceRoleOwner.
  ///
  /// In en, this message translates to:
  /// **'Owner'**
  String get spaceRoleOwner;

  /// No description provided for @spaceRoleAdmin.
  ///
  /// In en, this message translates to:
  /// **'Administrator'**
  String get spaceRoleAdmin;

  /// No description provided for @spaceRoleMember.
  ///
  /// In en, this message translates to:
  /// **'Member'**
  String get spaceRoleMember;

  /// No description provided for @spaceAccessTitle.
  ///
  /// In en, this message translates to:
  /// **'Roles and access'**
  String get spaceAccessTitle;

  /// No description provided for @spaceAccessHint.
  ///
  /// In en, this message translates to:
  /// **'Reusable permission sets, participant groups, and direct member roles. Every change is signed and audited.'**
  String get spaceAccessHint;

  /// No description provided for @spacePolicyAuditTitle.
  ///
  /// In en, this message translates to:
  /// **'Policy audit'**
  String get spacePolicyAuditTitle;

  /// No description provided for @spacePolicyAuditHint.
  ///
  /// In en, this message translates to:
  /// **'Signed access and retention changes. Entries cannot be edited or deleted.'**
  String get spacePolicyAuditHint;

  /// No description provided for @spaceSealHistoryTitle.
  ///
  /// In en, this message translates to:
  /// **'Settle early history'**
  String get spaceSealHistoryTitle;

  /// No description provided for @spaceSealHistoryHint.
  ///
  /// In en, this message translates to:
  /// **'Vouch, as owner, for the operations this Space has already applied — so the ordering stops re-deciding them.'**
  String get spaceSealHistoryHint;

  /// No description provided for @spaceSealHistoryConfirm.
  ///
  /// In en, this message translates to:
  /// **'The control log is ordered without clocks, because a date can be set by whoever writes the row. Rows written before that ordering carry no link to the promotion that authorised them, so a moderator action can be re-read as unauthorised.\n\nSettling records your word, as owner, for everything this device has accepted up to now. It does not undo verdicts already reached here, and it grants nobody a new power: signatures, chains and withdrawn authority still apply. What it does is stop the question being asked again.'**
  String get spaceSealHistoryConfirm;

  /// No description provided for @spaceSealHistoryAction.
  ///
  /// In en, this message translates to:
  /// **'Settle'**
  String get spaceSealHistoryAction;

  /// No description provided for @spaceSealHistoryDone.
  ///
  /// In en, this message translates to:
  /// **'Early history settled.'**
  String get spaceSealHistoryDone;

  /// No description provided for @spacePolicyAuditEmpty.
  ///
  /// In en, this message translates to:
  /// **'No policy changes have been signed yet.'**
  String get spacePolicyAuditEmpty;

  /// No description provided for @spacePolicyAuditAccess.
  ///
  /// In en, this message translates to:
  /// **'Access policy'**
  String get spacePolicyAuditAccess;

  /// No description provided for @spacePolicyAuditRetention.
  ///
  /// In en, this message translates to:
  /// **'Retention policy'**
  String get spacePolicyAuditRetention;

  /// No description provided for @spacePolicyAuditAccessSummary.
  ///
  /// In en, this message translates to:
  /// **'Revision {revision} · {roles} roles · {groups} groups · {assignments} direct assignments'**
  String spacePolicyAuditAccessSummary(
    int revision,
    int roles,
    int groups,
    int assignments,
  );

  /// No description provided for @spacePolicyAuditSignedBy.
  ///
  /// In en, this message translates to:
  /// **'Signed by {author}'**
  String spacePolicyAuditSignedBy(String author);

  /// No description provided for @spacePolicyAuditScopeSpace.
  ///
  /// In en, this message translates to:
  /// **'Entire community'**
  String get spacePolicyAuditScopeSpace;

  /// No description provided for @spacePolicyAuditScopeChannel.
  ///
  /// In en, this message translates to:
  /// **'Channel {channel}'**
  String spacePolicyAuditScopeChannel(String channel);

  /// No description provided for @spacePolicyAuditRetentionInherit.
  ///
  /// In en, this message translates to:
  /// **'inherits the community policy'**
  String get spacePolicyAuditRetentionInherit;

  /// No description provided for @spacePolicyAuditRetentionForever.
  ///
  /// In en, this message translates to:
  /// **'keeps history'**
  String get spacePolicyAuditRetentionForever;

  /// No description provided for @spacePolicyAuditMediaOnly.
  ///
  /// In en, this message translates to:
  /// **'media only'**
  String get spacePolicyAuditMediaOnly;

  /// No description provided for @spaceRecentActionsTitle.
  ///
  /// In en, this message translates to:
  /// **'Recent actions'**
  String get spaceRecentActionsTitle;

  /// No description provided for @spaceRecentActionsHint.
  ///
  /// In en, this message translates to:
  /// **'Signed administrative history. You see what your rights allow.'**
  String get spaceRecentActionsHint;

  /// No description provided for @spaceRecentActionsEmpty.
  ///
  /// In en, this message translates to:
  /// **'Nothing has been done here yet.'**
  String get spaceRecentActionsEmpty;

  /// No description provided for @spaceRecentActionsWithheld.
  ///
  /// In en, this message translates to:
  /// **'Event unavailable'**
  String get spaceRecentActionsWithheld;

  /// No description provided for @spaceRecentActionsWithheldHint.
  ///
  /// In en, this message translates to:
  /// **'Something happened here that your rights do not cover.'**
  String get spaceRecentActionsWithheldHint;

  /// No description provided for @spaceRecentActionsBy.
  ///
  /// In en, this message translates to:
  /// **'by {author}'**
  String spaceRecentActionsBy(String author);

  /// No description provided for @spaceActionMemberAdded.
  ///
  /// In en, this message translates to:
  /// **'Added {member}'**
  String spaceActionMemberAdded(String member);

  /// No description provided for @spaceActionMemberRemoved.
  ///
  /// In en, this message translates to:
  /// **'Removed {member}'**
  String spaceActionMemberRemoved(String member);

  /// No description provided for @spaceActionMemberLeft.
  ///
  /// In en, this message translates to:
  /// **'{member} left'**
  String spaceActionMemberLeft(String member);

  /// No description provided for @spaceActionRoleChanged.
  ///
  /// In en, this message translates to:
  /// **'Changed the role of {member}'**
  String spaceActionRoleChanged(String member);

  /// No description provided for @spaceActionOwnershipTransferred.
  ///
  /// In en, this message translates to:
  /// **'Handed ownership to {member}'**
  String spaceActionOwnershipTransferred(String member);

  /// No description provided for @spaceActionMemberMuted.
  ///
  /// In en, this message translates to:
  /// **'Muted {member}'**
  String spaceActionMemberMuted(String member);

  /// No description provided for @spaceActionMemberUnmuted.
  ///
  /// In en, this message translates to:
  /// **'Unmuted {member}'**
  String spaceActionMemberUnmuted(String member);

  /// No description provided for @spaceActionMemberBanned.
  ///
  /// In en, this message translates to:
  /// **'Banned {member}'**
  String spaceActionMemberBanned(String member);

  /// No description provided for @spaceActionModerationApplied.
  ///
  /// In en, this message translates to:
  /// **'Moderated {member}'**
  String spaceActionModerationApplied(String member);

  /// No description provided for @spaceActionModerationRevoked.
  ///
  /// In en, this message translates to:
  /// **'Lifted a moderation action on {member}'**
  String spaceActionModerationRevoked(String member);

  /// No description provided for @spaceActionChannelCreated.
  ///
  /// In en, this message translates to:
  /// **'Created a channel'**
  String get spaceActionChannelCreated;

  /// No description provided for @spaceActionChannelUpdated.
  ///
  /// In en, this message translates to:
  /// **'Changed a channel'**
  String get spaceActionChannelUpdated;

  /// No description provided for @spaceActionSpaceRenamed.
  ///
  /// In en, this message translates to:
  /// **'Renamed the community'**
  String get spaceActionSpaceRenamed;

  /// No description provided for @spaceActionSpaceDescriptionChanged.
  ///
  /// In en, this message translates to:
  /// **'Changed the description'**
  String get spaceActionSpaceDescriptionChanged;

  /// No description provided for @spaceActionSpaceProfileMediaChanged.
  ///
  /// In en, this message translates to:
  /// **'Changed the avatar or cover'**
  String get spaceActionSpaceProfileMediaChanged;

  /// No description provided for @spaceActionRulesPublished.
  ///
  /// In en, this message translates to:
  /// **'Published new rules'**
  String get spaceActionRulesPublished;

  /// No description provided for @spaceActionRulesAccepted.
  ///
  /// In en, this message translates to:
  /// **'{member} accepted the rules'**
  String spaceActionRulesAccepted(String member);

  /// No description provided for @spaceActionAccessPolicyChanged.
  ///
  /// In en, this message translates to:
  /// **'Changed roles and access'**
  String get spaceActionAccessPolicyChanged;

  /// No description provided for @spaceActionRetentionChanged.
  ///
  /// In en, this message translates to:
  /// **'Changed the retention policy'**
  String get spaceActionRetentionChanged;

  /// No description provided for @spaceActionSpaceArchived.
  ///
  /// In en, this message translates to:
  /// **'Archived the community'**
  String get spaceActionSpaceArchived;

  /// No description provided for @spaceActionSpaceDeleted.
  ///
  /// In en, this message translates to:
  /// **'Deleted the community'**
  String get spaceActionSpaceDeleted;

  /// No description provided for @spaceActionSpaceRestored.
  ///
  /// In en, this message translates to:
  /// **'Restored the community'**
  String get spaceActionSpaceRestored;

  /// No description provided for @spaceActionPostPinChanged.
  ///
  /// In en, this message translates to:
  /// **'Changed the pinned publication'**
  String get spaceActionPostPinChanged;

  /// No description provided for @spaceActionRecommendationCampaignChanged.
  ///
  /// In en, this message translates to:
  /// **'Changed a recommendation campaign'**
  String get spaceActionRecommendationCampaignChanged;

  /// No description provided for @spaceActionRecommendationPolicyChanged.
  ///
  /// In en, this message translates to:
  /// **'Changed the recommendation policy'**
  String get spaceActionRecommendationPolicyChanged;

  /// No description provided for @spaceActionEncryptionRotated.
  ///
  /// In en, this message translates to:
  /// **'Rotated the encryption key'**
  String get spaceActionEncryptionRotated;

  /// No description provided for @spaceActionCheckpointRecorded.
  ///
  /// In en, this message translates to:
  /// **'Recorded a control checkpoint'**
  String get spaceActionCheckpointRecorded;

  /// No description provided for @spaceActionAuthorityWithdrawn.
  ///
  /// In en, this message translates to:
  /// **'Withdrew {member}\'s authority retroactively'**
  String spaceActionAuthorityWithdrawn(String member);

  /// No description provided for @spaceActionAuthorityReturned.
  ///
  /// In en, this message translates to:
  /// **'Returned {member}\'s authority'**
  String spaceActionAuthorityReturned(String member);

  /// No description provided for @spaceActionOther.
  ///
  /// In en, this message translates to:
  /// **'Performed an administrative action'**
  String get spaceActionOther;

  /// No description provided for @spaceActionDetailChannel.
  ///
  /// In en, this message translates to:
  /// **'Channel “{channel}”'**
  String spaceActionDetailChannel(String channel);

  /// No description provided for @spaceActionDetailNewName.
  ///
  /// In en, this message translates to:
  /// **'New name: {name}'**
  String spaceActionDetailNewName(String name);

  /// No description provided for @spaceActionDetailRole.
  ///
  /// In en, this message translates to:
  /// **'Role: {role}'**
  String spaceActionDetailRole(String role);

  /// No description provided for @spaceActionDetailModeration.
  ///
  /// In en, this message translates to:
  /// **'Action: {action}'**
  String spaceActionDetailModeration(String action);

  /// No description provided for @spaceAccessDelegatedHint.
  ///
  /// In en, this message translates to:
  /// **'You can manage only roles below your current permission ceiling. Your own roles and peer managers are locked.'**
  String get spaceAccessDelegatedHint;

  /// No description provided for @spaceAccessEmpty.
  ///
  /// In en, this message translates to:
  /// **'No custom roles yet. Built-in community roles continue to apply.'**
  String get spaceAccessEmpty;

  /// No description provided for @spaceAccessRoles.
  ///
  /// In en, this message translates to:
  /// **'Custom roles'**
  String get spaceAccessRoles;

  /// No description provided for @spaceAccessGroups.
  ///
  /// In en, this message translates to:
  /// **'Participant groups'**
  String get spaceAccessGroups;

  /// No description provided for @spaceAccessRoleAdd.
  ///
  /// In en, this message translates to:
  /// **'Add role'**
  String get spaceAccessRoleAdd;

  /// No description provided for @spaceAccessRoleEdit.
  ///
  /// In en, this message translates to:
  /// **'Edit role'**
  String get spaceAccessRoleEdit;

  /// No description provided for @spaceAccessRoleDelete.
  ///
  /// In en, this message translates to:
  /// **'Delete role'**
  String get spaceAccessRoleDelete;

  /// No description provided for @spaceAccessRoleDeleteConfirm.
  ///
  /// In en, this message translates to:
  /// **'Delete the role “{name}”? Its assignments will be removed in the same signed change.'**
  String spaceAccessRoleDeleteConfirm(Object name);

  /// No description provided for @spaceAccessRoleName.
  ///
  /// In en, this message translates to:
  /// **'Role name'**
  String get spaceAccessRoleName;

  /// No description provided for @spaceAccessRoleGrantSummary.
  ///
  /// In en, this message translates to:
  /// **'{permissions, plural, =1{1 permission} other{{permissions} permissions}} · {areas, plural, =1{1 area} other{{areas} areas}}'**
  String spaceAccessRoleGrantSummary(num areas, num permissions);

  /// No description provided for @spaceAccessPermissionAreas.
  ///
  /// In en, this message translates to:
  /// **'Permission areas'**
  String get spaceAccessPermissionAreas;

  /// No description provided for @spaceAccessAddArea.
  ///
  /// In en, this message translates to:
  /// **'Add another area'**
  String get spaceAccessAddArea;

  /// No description provided for @spaceAccessAddDenyArea.
  ///
  /// In en, this message translates to:
  /// **'Deny area'**
  String get spaceAccessAddDenyArea;

  /// No description provided for @spaceAccessDenyScopeLabel.
  ///
  /// In en, this message translates to:
  /// **'Denied area'**
  String get spaceAccessDenyScopeLabel;

  /// No description provided for @spaceAccessScopeLabel.
  ///
  /// In en, this message translates to:
  /// **'Area'**
  String get spaceAccessScopeLabel;

  /// No description provided for @spaceAccessScopeTarget.
  ///
  /// In en, this message translates to:
  /// **'Category or channel'**
  String get spaceAccessScopeTarget;

  /// No description provided for @spaceAccessScopeSpace.
  ///
  /// In en, this message translates to:
  /// **'Entire community'**
  String get spaceAccessScopeSpace;

  /// No description provided for @spaceAccessScopeCategory.
  ///
  /// In en, this message translates to:
  /// **'Category'**
  String get spaceAccessScopeCategory;

  /// No description provided for @spaceAccessScopeChannel.
  ///
  /// In en, this message translates to:
  /// **'Channel'**
  String get spaceAccessScopeChannel;

  /// No description provided for @spaceAccessScopePosts.
  ///
  /// In en, this message translates to:
  /// **'Publications'**
  String get spaceAccessScopePosts;

  /// No description provided for @spaceAccessScopeModeration.
  ///
  /// In en, this message translates to:
  /// **'Moderation'**
  String get spaceAccessScopeModeration;

  /// No description provided for @spaceAccessScopeMembers.
  ///
  /// In en, this message translates to:
  /// **'Members'**
  String get spaceAccessScopeMembers;

  /// No description provided for @spaceAccessScopeRoles.
  ///
  /// In en, this message translates to:
  /// **'Roles'**
  String get spaceAccessScopeRoles;

  /// No description provided for @spaceAccessScopeSettings.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get spaceAccessScopeSettings;

  /// No description provided for @spaceAccessScopeEncryption.
  ///
  /// In en, this message translates to:
  /// **'Encryption'**
  String get spaceAccessScopeEncryption;

  /// No description provided for @spaceAccessScopeStorage.
  ///
  /// In en, this message translates to:
  /// **'Storage'**
  String get spaceAccessScopeStorage;

  /// No description provided for @spaceAccessGroupAdd.
  ///
  /// In en, this message translates to:
  /// **'Add group'**
  String get spaceAccessGroupAdd;

  /// No description provided for @spaceAccessGroupEdit.
  ///
  /// In en, this message translates to:
  /// **'Edit group'**
  String get spaceAccessGroupEdit;

  /// No description provided for @spaceAccessGroupDelete.
  ///
  /// In en, this message translates to:
  /// **'Delete group'**
  String get spaceAccessGroupDelete;

  /// No description provided for @spaceAccessGroupDeleteConfirm.
  ///
  /// In en, this message translates to:
  /// **'Delete the participant group “{name}”?'**
  String spaceAccessGroupDeleteConfirm(Object name);

  /// No description provided for @spaceAccessGroupName.
  ///
  /// In en, this message translates to:
  /// **'Group name'**
  String get spaceAccessGroupName;

  /// No description provided for @spaceAccessGroupSummary.
  ///
  /// In en, this message translates to:
  /// **'{members, plural, =1{1 member} other{{members} members}} · {roles, plural, =1{1 role} other{{roles} roles}}'**
  String spaceAccessGroupSummary(num members, num roles);

  /// No description provided for @spaceAccessDirectRoles.
  ///
  /// In en, this message translates to:
  /// **'Assign custom roles'**
  String get spaceAccessDirectRoles;

  /// No description provided for @spaceAccessNoRoles.
  ///
  /// In en, this message translates to:
  /// **'Create a custom role before assigning it.'**
  String get spaceAccessNoRoles;

  /// No description provided for @spacePermissionView.
  ///
  /// In en, this message translates to:
  /// **'View community'**
  String get spacePermissionView;

  /// No description provided for @spacePermissionDistributeContent.
  ///
  /// In en, this message translates to:
  /// **'Distribute content'**
  String get spacePermissionDistributeContent;

  /// No description provided for @spacePermissionPublishMessages.
  ///
  /// In en, this message translates to:
  /// **'Publish messages'**
  String get spacePermissionPublishMessages;

  /// No description provided for @spacePermissionPublishPosts.
  ///
  /// In en, this message translates to:
  /// **'Publish posts'**
  String get spacePermissionPublishPosts;

  /// No description provided for @spacePermissionManagePosts.
  ///
  /// In en, this message translates to:
  /// **'Manage posts'**
  String get spacePermissionManagePosts;

  /// No description provided for @spacePermissionManageRecommendations.
  ///
  /// In en, this message translates to:
  /// **'Manage recommendations'**
  String get spacePermissionManageRecommendations;

  /// No description provided for @spacePermissionEnterVoice.
  ///
  /// In en, this message translates to:
  /// **'Join voice'**
  String get spacePermissionEnterVoice;

  /// No description provided for @spacePermissionManageMembers.
  ///
  /// In en, this message translates to:
  /// **'Manage members'**
  String get spacePermissionManageMembers;

  /// No description provided for @spacePermissionManageRoles.
  ///
  /// In en, this message translates to:
  /// **'Manage roles'**
  String get spacePermissionManageRoles;

  /// No description provided for @spacePermissionModerate.
  ///
  /// In en, this message translates to:
  /// **'Moderate'**
  String get spacePermissionModerate;

  /// No description provided for @spacePermissionManageSettings.
  ///
  /// In en, this message translates to:
  /// **'Manage settings'**
  String get spacePermissionManageSettings;

  /// No description provided for @spacePermissionManageEncryption.
  ///
  /// In en, this message translates to:
  /// **'Manage encryption'**
  String get spacePermissionManageEncryption;

  /// No description provided for @spacePermissionManageStorage.
  ///
  /// In en, this message translates to:
  /// **'Manage storage and retention'**
  String get spacePermissionManageStorage;

  /// No description provided for @spacePermissionManageChannels.
  ///
  /// In en, this message translates to:
  /// **'Manage channels'**
  String get spacePermissionManageChannels;

  /// No description provided for @spaceMemberMuted.
  ///
  /// In en, this message translates to:
  /// **'Cannot publish until unmuted'**
  String get spaceMemberMuted;

  /// No description provided for @spaceMemberUnmute.
  ///
  /// In en, this message translates to:
  /// **'Allow publishing'**
  String get spaceMemberUnmute;

  /// No description provided for @spaceMemberPromote.
  ///
  /// In en, this message translates to:
  /// **'Make administrator'**
  String get spaceMemberPromote;

  /// No description provided for @spaceMemberDemote.
  ///
  /// In en, this message translates to:
  /// **'Make member'**
  String get spaceMemberDemote;

  /// No description provided for @spaceMemberRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove from community'**
  String get spaceMemberRemove;

  /// No description provided for @spaceMemberRemoveConfirm.
  ///
  /// In en, this message translates to:
  /// **'Remove {member} and rotate access keys?'**
  String spaceMemberRemoveConfirm(String member);

  /// No description provided for @spaceMemberBan.
  ///
  /// In en, this message translates to:
  /// **'Block in community'**
  String get spaceMemberBan;

  /// No description provided for @spaceMemberBanConfirm.
  ///
  /// In en, this message translates to:
  /// **'Permanently block {member}? Their membership will be revoked and protected access keys will be rotated. The signed action remains in the moderation history and can be appealed.'**
  String spaceMemberBanConfirm(String member);

  /// No description provided for @spaceMemberTransferOwnership.
  ///
  /// In en, this message translates to:
  /// **'Transfer ownership'**
  String get spaceMemberTransferOwnership;

  /// No description provided for @spaceMemberTransferOwnershipConfirm.
  ///
  /// In en, this message translates to:
  /// **'Transfer ownership to {member}? You will become an administrator, and only the new owner can transfer it back.'**
  String spaceMemberTransferOwnershipConfirm(String member);

  /// No description provided for @spaceAuthorityWithdraw.
  ///
  /// In en, this message translates to:
  /// **'Withdraw past authority'**
  String get spaceAuthorityWithdraw;

  /// No description provided for @spaceAuthorityReturn.
  ///
  /// In en, this message translates to:
  /// **'Return authority'**
  String get spaceAuthorityReturn;

  /// No description provided for @spaceAuthorityWithdrawConfirm.
  ///
  /// In en, this message translates to:
  /// **'From which point should {member}\'s decisions stop counting? Blocks and mutes they applied after it are undone. Deleted content and key rotations cannot be brought back.'**
  String spaceAuthorityWithdrawConfirm(String member);

  /// No description provided for @spaceAuthorityWithdrawSinceHours.
  ///
  /// In en, this message translates to:
  /// **'{hours, plural, one{The last hour} other{The last {hours} hours}}'**
  String spaceAuthorityWithdrawSinceHours(int hours);

  /// No description provided for @spaceAuthorityWithdrawSinceDays.
  ///
  /// In en, this message translates to:
  /// **'{days, plural, one{The last day} other{The last {days} days}}'**
  String spaceAuthorityWithdrawSinceDays(int days);

  /// No description provided for @spaceAuthorityWithdrawSinceAlways.
  ///
  /// In en, this message translates to:
  /// **'Everything they ever decided'**
  String get spaceAuthorityWithdrawSinceAlways;

  /// No description provided for @spaceRenameTitle.
  ///
  /// In en, this message translates to:
  /// **'Rename community'**
  String get spaceRenameTitle;

  /// No description provided for @spaceRenameAction.
  ///
  /// In en, this message translates to:
  /// **'Rename'**
  String get spaceRenameAction;

  /// No description provided for @spaceRenameDenied.
  ///
  /// In en, this message translates to:
  /// **'You do not have permission to rename this community'**
  String get spaceRenameDenied;

  /// No description provided for @spaceLeave.
  ///
  /// In en, this message translates to:
  /// **'Leave community'**
  String get spaceLeave;

  /// No description provided for @spaceLeaveConfirm.
  ///
  /// In en, this message translates to:
  /// **'You will lose access to its channels and publications. Protected keys will be rotated for the remaining members.'**
  String get spaceLeaveConfirm;

  /// No description provided for @spaceOwnerLeaveHint.
  ///
  /// In en, this message translates to:
  /// **'Transfer ownership to another member before leaving the community.'**
  String get spaceOwnerLeaveHint;

  /// No description provided for @spaceReplicationTitle.
  ///
  /// In en, this message translates to:
  /// **'Copy redistribution'**
  String get spaceReplicationTitle;

  /// No description provided for @spaceReplicationNeighbors.
  ///
  /// In en, this message translates to:
  /// **'Distribute through {count} nearby members'**
  String spaceReplicationNeighbors(int count);

  /// No description provided for @spaceReplicationHint.
  ///
  /// In en, this message translates to:
  /// **'Copies are held by members allowed to distribute content. More of them means better availability and recovery, at the cost of traffic here.'**
  String get spaceReplicationHint;

  /// No description provided for @spaceYou.
  ///
  /// In en, this message translates to:
  /// **'You'**
  String get spaceYou;

  /// No description provided for @feedEmpty.
  ///
  /// In en, this message translates to:
  /// **'Your feed is empty'**
  String get feedEmpty;

  /// No description provided for @feedEmptyHint.
  ///
  /// In en, this message translates to:
  /// **'Publications from enabled communities will appear here in chronological order.'**
  String get feedEmptyHint;

  /// No description provided for @feedPostHide.
  ///
  /// In en, this message translates to:
  /// **'Hide from Feed'**
  String get feedPostHide;

  /// No description provided for @feedPostHidden.
  ///
  /// In en, this message translates to:
  /// **'Publication hidden from your Feed'**
  String get feedPostHidden;

  /// No description provided for @feedPostUndo.
  ///
  /// In en, this message translates to:
  /// **'Undo'**
  String get feedPostUndo;

  /// No description provided for @feedPostHideFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not update this Feed preference'**
  String get feedPostHideFailed;

  /// No description provided for @feedFilterTitle.
  ///
  /// In en, this message translates to:
  /// **'Filter publications'**
  String get feedFilterTitle;

  /// No description provided for @feedFilterAll.
  ///
  /// In en, this message translates to:
  /// **'All'**
  String get feedFilterAll;

  /// No description provided for @feedFilterApply.
  ///
  /// In en, this message translates to:
  /// **'Apply'**
  String get feedFilterApply;

  /// No description provided for @feedFilterEmptyHint.
  ///
  /// In en, this message translates to:
  /// **'No publications match the selected filters.'**
  String get feedFilterEmptyHint;

  /// No description provided for @feedFilterUpdateFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not update the Feed filter'**
  String get feedFilterUpdateFailed;

  /// No description provided for @feedFilterMentionsOnly.
  ///
  /// In en, this message translates to:
  /// **'Only publications that mention me'**
  String get feedFilterMentionsOnly;

  /// No description provided for @feedFilterMentionsOnlyHint.
  ///
  /// In en, this message translates to:
  /// **'The canonical node_id is matched even when a contact name or DHT login is displayed.'**
  String get feedFilterMentionsOnlyHint;

  /// No description provided for @feedFilterTypesTitle.
  ///
  /// In en, this message translates to:
  /// **'Publication type'**
  String get feedFilterTypesTitle;

  /// No description provided for @feedFilterTimeTitle.
  ///
  /// In en, this message translates to:
  /// **'Publication time'**
  String get feedFilterTimeTitle;

  /// No description provided for @feedFilterTimeAll.
  ///
  /// In en, this message translates to:
  /// **'Any time'**
  String get feedFilterTimeAll;

  /// No description provided for @feedFilterTimeHour.
  ///
  /// In en, this message translates to:
  /// **'Last hour'**
  String get feedFilterTimeHour;

  /// No description provided for @feedFilterTimeDay.
  ///
  /// In en, this message translates to:
  /// **'Last day'**
  String get feedFilterTimeDay;

  /// No description provided for @feedFilterTimeWeek.
  ///
  /// In en, this message translates to:
  /// **'Last week'**
  String get feedFilterTimeWeek;

  /// No description provided for @feedFilterTimeMonth.
  ///
  /// In en, this message translates to:
  /// **'Last month'**
  String get feedFilterTimeMonth;

  /// No description provided for @feedFilterTimeCustom.
  ///
  /// In en, this message translates to:
  /// **'Custom date and time'**
  String get feedFilterTimeCustom;

  /// No description provided for @feedFilterCommunitiesTitle.
  ///
  /// In en, this message translates to:
  /// **'Communities'**
  String get feedFilterCommunitiesTitle;

  /// No description provided for @feedFilterAllCommunities.
  ///
  /// In en, this message translates to:
  /// **'All communities'**
  String get feedFilterAllCommunities;

  /// No description provided for @chatsEmpty.
  ///
  /// In en, this message translates to:
  /// **'No conversations yet'**
  String get chatsEmpty;

  /// No description provided for @chatsEmptyHint.
  ///
  /// In en, this message translates to:
  /// **'Start a new chat to begin messaging'**
  String get chatsEmptyHint;

  /// No description provided for @chatNewMessageHint.
  ///
  /// In en, this message translates to:
  /// **'Message'**
  String get chatNewMessageHint;

  /// No description provided for @chatSend.
  ///
  /// In en, this message translates to:
  /// **'Send'**
  String get chatSend;

  /// No description provided for @notificationNewMessage.
  ///
  /// In en, this message translates to:
  /// **'New message'**
  String get notificationNewMessage;

  /// No description provided for @notificationMention.
  ///
  /// In en, this message translates to:
  /// **'You were mentioned'**
  String get notificationMention;

  /// No description provided for @notificationReply.
  ///
  /// In en, this message translates to:
  /// **'Reply'**
  String get notificationReply;

  /// No description provided for @notificationReplyHint.
  ///
  /// In en, this message translates to:
  /// **'Message…'**
  String get notificationReplyHint;

  /// No description provided for @notificationsTitle.
  ///
  /// In en, this message translates to:
  /// **'Notifications'**
  String get notificationsTitle;

  /// No description provided for @notificationsEnabled.
  ///
  /// In en, this message translates to:
  /// **'Show notifications'**
  String get notificationsEnabled;

  /// No description provided for @notificationsPreview.
  ///
  /// In en, this message translates to:
  /// **'Message preview'**
  String get notificationsPreview;

  /// No description provided for @notificationsPreviewHidden.
  ///
  /// In en, this message translates to:
  /// **'Hidden (“new message”, no sender or text)'**
  String get notificationsPreviewHidden;

  /// No description provided for @notificationsPreviewFull.
  ///
  /// In en, this message translates to:
  /// **'Full (sender and text)'**
  String get notificationsPreviewFull;

  /// No description provided for @mentionsTitle.
  ///
  /// In en, this message translates to:
  /// **'Mentions'**
  String get mentionsTitle;

  /// No description provided for @mentionsOpenTooltip.
  ///
  /// In en, this message translates to:
  /// **'All mentions'**
  String get mentionsOpenTooltip;

  /// No description provided for @mentionsEmpty.
  ///
  /// In en, this message translates to:
  /// **'No mentions yet'**
  String get mentionsEmpty;

  /// No description provided for @mentionsEmptyHint.
  ///
  /// In en, this message translates to:
  /// **'Messages, community posts and comments that mention you will appear here.'**
  String get mentionsEmptyHint;

  /// No description provided for @mentionsLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not load mentions'**
  String get mentionsLoadFailed;

  /// No description provided for @chatRequestSent.
  ///
  /// In en, this message translates to:
  /// **'Waiting for a response — delivery may take time'**
  String get chatRequestSent;

  /// No description provided for @chatRequestResent.
  ///
  /// In en, this message translates to:
  /// **'Sent again — waiting for approval'**
  String get chatRequestResent;

  /// No description provided for @chatRequestNotDelivered.
  ///
  /// In en, this message translates to:
  /// **'The request is saved on this device. Relay delivery has not been confirmed yet.'**
  String get chatRequestNotDelivered;

  /// No description provided for @chatRequestResend.
  ///
  /// In en, this message translates to:
  /// **'Send again'**
  String get chatRequestResend;

  /// No description provided for @chatRequestCancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get chatRequestCancel;

  /// No description provided for @chatRequestCancelTitle.
  ///
  /// In en, this message translates to:
  /// **'Cancel request?'**
  String get chatRequestCancelTitle;

  /// No description provided for @chatRequestCancelBody.
  ///
  /// In en, this message translates to:
  /// **'Removes this request and conversation from your device. If it already reached them, they may have seen it.'**
  String get chatRequestCancelBody;

  /// No description provided for @chatBlockedContact.
  ///
  /// In en, this message translates to:
  /// **'You blocked this contact'**
  String get chatBlockedContact;

  /// No description provided for @chatHeldWhileBlocked.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 message arrived while this contact was blocked} other{{count} messages arrived while this contact was blocked}}'**
  String chatHeldWhileBlocked(int count);

  /// No description provided for @chatHeldShow.
  ///
  /// In en, this message translates to:
  /// **'Show'**
  String get chatHeldShow;

  /// No description provided for @chatHeldDiscard.
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get chatHeldDiscard;

  /// No description provided for @chatHeldLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not load messages saved while this contact was blocked.'**
  String get chatHeldLoadFailed;

  /// No description provided for @chatRequestHint.
  ///
  /// In en, this message translates to:
  /// **'Write a connection request…'**
  String get chatRequestHint;

  /// No description provided for @chatAttachTooltip.
  ///
  /// In en, this message translates to:
  /// **'Attach a file'**
  String get chatAttachTooltip;

  /// No description provided for @chatVoiceMicDenied.
  ///
  /// In en, this message translates to:
  /// **'Microphone access denied'**
  String get chatVoiceMicDenied;

  /// No description provided for @chatVoiceTooltip.
  ///
  /// In en, this message translates to:
  /// **'Voice message'**
  String get chatVoiceTooltip;

  /// No description provided for @chatVnoteTooltip.
  ///
  /// In en, this message translates to:
  /// **'Video message'**
  String get chatVnoteTooltip;

  /// No description provided for @attachmentPreviewPhoto.
  ///
  /// In en, this message translates to:
  /// **'Photo'**
  String get attachmentPreviewPhoto;

  /// No description provided for @attachmentPreviewVideo.
  ///
  /// In en, this message translates to:
  /// **'Video'**
  String get attachmentPreviewVideo;

  /// No description provided for @attachmentPreviewSticker.
  ///
  /// In en, this message translates to:
  /// **'Sticker'**
  String get attachmentPreviewSticker;

  /// No description provided for @stickerTitle.
  ///
  /// In en, this message translates to:
  /// **'Stickers'**
  String get stickerTitle;

  /// No description provided for @stickerImport.
  ///
  /// In en, this message translates to:
  /// **'Import from photos'**
  String get stickerImport;

  /// No description provided for @groupCreateTitle.
  ///
  /// In en, this message translates to:
  /// **'New group chat'**
  String get groupCreateTitle;

  /// No description provided for @groupCreateAction.
  ///
  /// In en, this message translates to:
  /// **'Create'**
  String get groupCreateAction;

  /// No description provided for @groupOperationFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not update the group. Check the network and try again.'**
  String get groupOperationFailed;

  /// No description provided for @groupEncrypted.
  ///
  /// In en, this message translates to:
  /// **'End-to-end encrypted'**
  String get groupEncrypted;

  /// No description provided for @groupEncryptionPending.
  ///
  /// In en, this message translates to:
  /// **'Encryption upgrade pending'**
  String get groupEncryptionPending;

  /// No description provided for @groupNameHint.
  ///
  /// In en, this message translates to:
  /// **'Group chat name'**
  String get groupNameHint;

  /// No description provided for @groupNoMessages.
  ///
  /// In en, this message translates to:
  /// **'No messages yet'**
  String get groupNoMessages;

  /// No description provided for @groupMembersTooltip.
  ///
  /// In en, this message translates to:
  /// **'Members'**
  String get groupMembersTooltip;

  /// No description provided for @groupSyncSettingsTooltip.
  ///
  /// In en, this message translates to:
  /// **'Chat synchronization'**
  String get groupSyncSettingsTooltip;

  /// No description provided for @groupConvertToCommunity.
  ///
  /// In en, this message translates to:
  /// **'Convert to community'**
  String get groupConvertToCommunity;

  /// No description provided for @groupHideAfterReadTitle.
  ///
  /// In en, this message translates to:
  /// **'Hide after reading'**
  String get groupHideAfterReadTitle;

  /// No description provided for @groupHideAfterReadLocalTitle.
  ///
  /// In en, this message translates to:
  /// **'Hide after reading (this device)'**
  String get groupHideAfterReadLocalTitle;

  /// No description provided for @groupHideAfterReadSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Asks every member’s device to hide a message this long after it was first shown there. The log keeps the message — hiding is about the screen, and a device is free not to honour the request.'**
  String get groupHideAfterReadSubtitle;

  /// No description provided for @groupHideAfterReadLocalSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Only this device. If the group also asks for a window, the shorter of the two wins.'**
  String get groupHideAfterReadLocalSubtitle;

  /// No description provided for @groupDisappearingTooltip.
  ///
  /// In en, this message translates to:
  /// **'Disappearing messages'**
  String get groupDisappearingTooltip;

  /// No description provided for @groupDisappearingTitle.
  ///
  /// In en, this message translates to:
  /// **'Disappearing messages'**
  String get groupDisappearingTitle;

  /// No description provided for @groupDisappearingSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Messages in this group are erased for EVERYONE once the window passes. Only the owner can change it, and members on an older build keep their copies.'**
  String get groupDisappearingSubtitle;

  /// No description provided for @groupDisappearingOff.
  ///
  /// In en, this message translates to:
  /// **'Do not delete'**
  String get groupDisappearingOff;

  /// No description provided for @groupDisappearingCustom.
  ///
  /// In en, this message translates to:
  /// **'Custom'**
  String get groupDisappearingCustom;

  /// No description provided for @groupDisappearingCustomTitle.
  ///
  /// In en, this message translates to:
  /// **'Custom window'**
  String get groupDisappearingCustomTitle;

  /// No description provided for @groupDisappearingMinutesSuffix.
  ///
  /// In en, this message translates to:
  /// **'min'**
  String get groupDisappearingMinutesSuffix;

  /// No description provided for @groupDisappearingFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not change the window'**
  String get groupDisappearingFailed;

  /// No description provided for @groupConvertConfirm.
  ///
  /// In en, this message translates to:
  /// **'This chat becomes a community with channels, publications and a feed. Members and history are kept. It moves to Communities. This cannot be undone.'**
  String get groupConvertConfirm;

  /// No description provided for @groupConvertAction.
  ///
  /// In en, this message translates to:
  /// **'Convert'**
  String get groupConvertAction;

  /// No description provided for @groupSyncNeighborsTitle.
  ///
  /// In en, this message translates to:
  /// **'Chat synchronization'**
  String get groupSyncNeighborsTitle;

  /// No description provided for @groupSyncNeighborsLabel.
  ///
  /// In en, this message translates to:
  /// **'Neighbours: {count}'**
  String groupSyncNeighborsLabel(int count);

  /// No description provided for @groupRouteSyncPending.
  ///
  /// In en, this message translates to:
  /// **'Group sync is still pending. Updates or receipts are still queued. Messages may already have reached their recipients.'**
  String get groupRouteSyncPending;

  /// No description provided for @communityRouteSyncPending.
  ///
  /// In en, this message translates to:
  /// **'Community sync is still pending. Updates or receipts are still queued. Messages may already have reached their recipients.'**
  String get communityRouteSyncPending;

  /// No description provided for @groupRouteCheck.
  ///
  /// In en, this message translates to:
  /// **'Check group connections'**
  String get groupRouteCheck;

  /// No description provided for @groupRouteDirect.
  ///
  /// In en, this message translates to:
  /// **'Members connected directly — {count}. Connected via Yggdrasil — {ygg}.'**
  String groupRouteDirect(int count, int ygg);

  /// No description provided for @groupRouteMediaDenied.
  ///
  /// In en, this message translates to:
  /// **'Connected members blocked from direct group call audio and video by your settings — {count}. Direct calls require an accepted contact and P2P permission.'**
  String groupRouteMediaDenied(int count);

  /// No description provided for @groupRouteMediaUnknown.
  ///
  /// In en, this message translates to:
  /// **'Connected members whose direct group call permission could not be checked — {count}.'**
  String groupRouteMediaUnknown(int count);

  /// No description provided for @groupRouteFilesDenied.
  ///
  /// In en, this message translates to:
  /// **'Connected members your P2P settings prevent you from downloading attachments from directly — {count}. Another permitted member may have a copy.'**
  String groupRouteFilesDenied(int count);

  /// No description provided for @groupRouteFilesUnknown.
  ///
  /// In en, this message translates to:
  /// **'Connected members whose direct download permission could not be checked — {count}.'**
  String groupRouteFilesUnknown(int count);

  /// No description provided for @groupRouteNostr.
  ///
  /// In en, this message translates to:
  /// **'Other members with a recent Nostr relay response — {count}. Only recipients can confirm delivery.'**
  String groupRouteNostr(int count);

  /// No description provided for @groupRouteDisabled.
  ///
  /// In en, this message translates to:
  /// **'Chats with Nostr group updates turned off here — {count}. Both contacts must enable updates in their private chat.'**
  String groupRouteDisabled(int count);

  /// No description provided for @groupRouteRefreshNeeded.
  ///
  /// In en, this message translates to:
  /// **'Members without confirmed contact certificates for Nostr — {count}. Connect directly in Veil to try to refresh them.'**
  String groupRouteRefreshNeeded(int count);

  /// No description provided for @groupRouteWaiting.
  ///
  /// In en, this message translates to:
  /// **'Members without a recent Nostr relay response — {count}.'**
  String groupRouteWaiting(int count);

  /// No description provided for @groupRouteRejected.
  ///
  /// In en, this message translates to:
  /// **'Chats where all responding Nostr relays rejected the latest publication — {count}. Check the relays selected in those private chats.'**
  String groupRouteRejected(int count);

  /// No description provided for @groupRouteUnconfirmed.
  ///
  /// In en, this message translates to:
  /// **'Chats where no Nostr relay confirmed the latest publication — {count}.'**
  String groupRouteUnconfirmed(int count);

  /// No description provided for @groupRoutePreparationFailed.
  ///
  /// In en, this message translates to:
  /// **'Chats where xVeil could not prepare the latest Nostr publication — {count}.'**
  String groupRoutePreparationFailed(int count);

  /// No description provided for @groupRoutePaused.
  ///
  /// In en, this message translates to:
  /// **'Nostr is paused for {count} members. Their chat settings allow it only when no Veil relay is connected.'**
  String groupRoutePaused(int count);

  /// No description provided for @groupRoutePartial.
  ///
  /// In en, this message translates to:
  /// **'Members without a direct connection — {count}.'**
  String groupRoutePartial(int count);

  /// No description provided for @groupRouteLimit.
  ///
  /// In en, this message translates to:
  /// **'Nostr can carry group and channel updates, attachment requests and availability notices. Calls and file transfers need a separate connection. To find a direct route through Nostr, both contacts must allow P2P and address sharing. A reachable address is still required. Queued messages retry automatically.'**
  String get groupRouteLimit;

  /// No description provided for @groupSyncNeighborsHint.
  ///
  /// In en, this message translates to:
  /// **'How many members this device exchanges chat history with. More neighbours improve redundancy but use more traffic. This setting is local to this device.'**
  String get groupSyncNeighborsHint;

  /// No description provided for @groupRenameTitle.
  ///
  /// In en, this message translates to:
  /// **'Rename group'**
  String get groupRenameTitle;

  /// No description provided for @groupRenameAction.
  ///
  /// In en, this message translates to:
  /// **'Rename'**
  String get groupRenameAction;

  /// No description provided for @groupRenameDenied.
  ///
  /// In en, this message translates to:
  /// **'You don\'t have permission to rename this group'**
  String get groupRenameDenied;

  /// No description provided for @groupMembers.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 member} other{{count} members}}'**
  String groupMembers(int count);

  /// No description provided for @groupReply.
  ///
  /// In en, this message translates to:
  /// **'Reply'**
  String get groupReply;

  /// No description provided for @groupAddMember.
  ///
  /// In en, this message translates to:
  /// **'Add'**
  String get groupAddMember;

  /// No description provided for @groupMute.
  ///
  /// In en, this message translates to:
  /// **'Mute'**
  String get groupMute;

  /// No description provided for @groupUnmute.
  ///
  /// In en, this message translates to:
  /// **'Unmute'**
  String get groupUnmute;

  /// No description provided for @groupPromote.
  ///
  /// In en, this message translates to:
  /// **'Make admin'**
  String get groupPromote;

  /// No description provided for @groupDemote.
  ///
  /// In en, this message translates to:
  /// **'Remove admin'**
  String get groupDemote;

  /// No description provided for @groupRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove from group'**
  String get groupRemove;

  /// No description provided for @groupLeave.
  ///
  /// In en, this message translates to:
  /// **'Leave group'**
  String get groupLeave;

  /// No description provided for @groupLeaveConfirm.
  ///
  /// In en, this message translates to:
  /// **'You will stop receiving this group\'s messages.'**
  String get groupLeaveConfirm;

  /// No description provided for @groupNoContactsToAdd.
  ///
  /// In en, this message translates to:
  /// **'No contacts left to add'**
  String get groupNoContactsToAdd;

  /// No description provided for @groupImageOnly.
  ///
  /// In en, this message translates to:
  /// **'Pick an image file'**
  String get groupImageOnly;

  /// No description provided for @groupImageTooLarge.
  ///
  /// In en, this message translates to:
  /// **'Image too large to send inline'**
  String get groupImageTooLarge;

  /// No description provided for @reactorsTitle.
  ///
  /// In en, this message translates to:
  /// **'Reactions'**
  String get reactorsTitle;

  /// No description provided for @reactorsYou.
  ///
  /// In en, this message translates to:
  /// **'You'**
  String get reactorsYou;

  /// No description provided for @settingsShowReactions.
  ///
  /// In en, this message translates to:
  /// **'Show reactions'**
  String get settingsShowReactions;

  /// No description provided for @settingsShowReactionsHint.
  ///
  /// In en, this message translates to:
  /// **'Reaction chips under messages and the quick-react bar in the message menu. Hiding is local only — reactions keep syncing.'**
  String get settingsShowReactionsHint;

  /// No description provided for @stickerEmpty.
  ///
  /// In en, this message translates to:
  /// **'No stickers yet — import your own pictures'**
  String get stickerEmpty;

  /// No description provided for @stickerSharePack.
  ///
  /// In en, this message translates to:
  /// **'Share pack'**
  String get stickerSharePack;

  /// No description provided for @stickerPackTitle.
  ///
  /// In en, this message translates to:
  /// **'Sticker pack'**
  String get stickerPackTitle;

  /// No description provided for @stickerPackDownload.
  ///
  /// In en, this message translates to:
  /// **'Download'**
  String get stickerPackDownload;

  /// No description provided for @stickerPackInstall.
  ///
  /// In en, this message translates to:
  /// **'Install'**
  String get stickerPackInstall;

  /// No description provided for @stickerImported.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 sticker added} other{{count} stickers added}}'**
  String stickerImported(int count);

  /// No description provided for @stickerPackChooseTarget.
  ///
  /// In en, this message translates to:
  /// **'Add to which pack?'**
  String get stickerPackChooseTarget;

  /// No description provided for @stickerPackNew.
  ///
  /// In en, this message translates to:
  /// **'New pack…'**
  String get stickerPackNew;

  /// No description provided for @stickerPackNameHint.
  ///
  /// In en, this message translates to:
  /// **'Pack name'**
  String get stickerPackNameHint;

  /// No description provided for @stickerPackRename.
  ///
  /// In en, this message translates to:
  /// **'Rename'**
  String get stickerPackRename;

  /// No description provided for @stickerPackDelete.
  ///
  /// In en, this message translates to:
  /// **'Delete pack'**
  String get stickerPackDelete;

  /// No description provided for @stickerPackDeleteConfirm.
  ///
  /// In en, this message translates to:
  /// **'Delete \"{name}\" and its stickers?'**
  String stickerPackDeleteConfirm(String name);

  /// No description provided for @stickerPackUnsigned.
  ///
  /// In en, this message translates to:
  /// **'Unsigned pack'**
  String get stickerPackUnsigned;

  /// No description provided for @stickerPackSignedBy.
  ///
  /// In en, this message translates to:
  /// **'Signed by {author}'**
  String stickerPackSignedBy(String author);

  /// No description provided for @stickerPackBadSignature.
  ///
  /// In en, this message translates to:
  /// **'Signature check failed — pack not installed'**
  String get stickerPackBadSignature;

  /// No description provided for @chatVnoteDenied.
  ///
  /// In en, this message translates to:
  /// **'Camera or microphone access denied'**
  String get chatVnoteDenied;

  /// No description provided for @chatVoiceRecordFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t record — try again'**
  String get chatVoiceRecordFailed;

  /// No description provided for @chatVoiceTranscribe.
  ///
  /// In en, this message translates to:
  /// **'Transcribe'**
  String get chatVoiceTranscribe;

  /// No description provided for @chatVoiceTranscribing.
  ///
  /// In en, this message translates to:
  /// **'Transcribing…'**
  String get chatVoiceTranscribing;

  /// No description provided for @chatVoiceTranscribeAs.
  ///
  /// In en, this message translates to:
  /// **'Read in another language…'**
  String get chatVoiceTranscribeAs;

  /// No description provided for @chatVoiceTranscribeLanguage.
  ///
  /// In en, this message translates to:
  /// **'Language'**
  String get chatVoiceTranscribeLanguage;

  /// No description provided for @chatVoiceTranscribeFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t transcribe'**
  String get chatVoiceTranscribeFailed;

  /// No description provided for @chatFileSave.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get chatFileSave;

  /// No description provided for @chatFileSaved.
  ///
  /// In en, this message translates to:
  /// **'File saved'**
  String get chatFileSaved;

  /// No description provided for @chatFileSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t save the file'**
  String get chatFileSaveFailed;

  /// No description provided for @chatFileIntegrityFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t verify this attachment. Get a fresh copy.'**
  String get chatFileIntegrityFailed;

  /// No description provided for @chatFileTooLarge.
  ///
  /// In en, this message translates to:
  /// **'File is too large'**
  String get chatFileTooLarge;

  /// No description provided for @chatFileUnreadable.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t read the file'**
  String get chatFileUnreadable;

  /// No description provided for @chatAttachmentSendFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not send the attachment. Try again.'**
  String get chatAttachmentSendFailed;

  /// No description provided for @chatDraftSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not save your message. Try again.'**
  String get chatDraftSaveFailed;

  /// No description provided for @chatRequestQueueFailed.
  ///
  /// In en, this message translates to:
  /// **'Your greeting was saved in the chat. The request could not be queued.'**
  String get chatRequestQueueFailed;

  /// No description provided for @chatMsgEdit.
  ///
  /// In en, this message translates to:
  /// **'Edit'**
  String get chatMsgEdit;

  /// No description provided for @chatMsgDeleteForEveryone.
  ///
  /// In en, this message translates to:
  /// **'Delete for everyone'**
  String get chatMsgDeleteForEveryone;

  /// No description provided for @chatMsgDeleteForMe.
  ///
  /// In en, this message translates to:
  /// **'Delete for me'**
  String get chatMsgDeleteForMe;

  /// No description provided for @chatMsgCopy.
  ///
  /// In en, this message translates to:
  /// **'Copy text'**
  String get chatMsgCopy;

  /// No description provided for @chatMsgCopied.
  ///
  /// In en, this message translates to:
  /// **'Copied'**
  String get chatMsgCopied;

  /// No description provided for @chatLoadEarlier.
  ///
  /// In en, this message translates to:
  /// **'Load earlier messages'**
  String get chatLoadEarlier;

  /// No description provided for @settingsChatPageSize.
  ///
  /// In en, this message translates to:
  /// **'Messages per page'**
  String get settingsChatPageSize;

  /// No description provided for @settingsChatPageSizeHint.
  ///
  /// In en, this message translates to:
  /// **'How many recent messages a chat loads; older ones load on demand'**
  String get settingsChatPageSizeHint;

  /// No description provided for @settingsCloseToTray.
  ///
  /// In en, this message translates to:
  /// **'Close to tray'**
  String get settingsCloseToTray;

  /// No description provided for @settingsCloseToTrayHint.
  ///
  /// In en, this message translates to:
  /// **'Closing the window hides it to the system tray and keeps running, so messages and notifications keep arriving. Off = closing quits.'**
  String get settingsCloseToTrayHint;

  /// No description provided for @navStorage.
  ///
  /// In en, this message translates to:
  /// **'Storage'**
  String get navStorage;

  /// No description provided for @navVideo.
  ///
  /// In en, this message translates to:
  /// **'Video'**
  String get navVideo;

  /// No description provided for @navMusic.
  ///
  /// In en, this message translates to:
  /// **'Music'**
  String get navMusic;

  /// No description provided for @mediaAll.
  ///
  /// In en, this message translates to:
  /// **'All'**
  String get mediaAll;

  /// No description provided for @mediaDevice.
  ///
  /// In en, this message translates to:
  /// **'On this device'**
  String get mediaDevice;

  /// No description provided for @mediaCloud.
  ///
  /// In en, this message translates to:
  /// **'Cloud'**
  String get mediaCloud;

  /// No description provided for @mediaChannels.
  ///
  /// In en, this message translates to:
  /// **'Channels'**
  String get mediaChannels;

  /// No description provided for @mediaFavorites.
  ///
  /// In en, this message translates to:
  /// **'Favorites'**
  String get mediaFavorites;

  /// No description provided for @mediaHistory.
  ///
  /// In en, this message translates to:
  /// **'History'**
  String get mediaHistory;

  /// No description provided for @mediaImport.
  ///
  /// In en, this message translates to:
  /// **'Import private copies'**
  String get mediaImport;

  /// No description provided for @mediaImportFailed.
  ///
  /// In en, this message translates to:
  /// **'Some files could not be imported. Check their availability and free space.'**
  String get mediaImportFailed;

  /// No description provided for @mediaPlaylistName.
  ///
  /// In en, this message translates to:
  /// **'Playlist name'**
  String get mediaPlaylistName;

  /// No description provided for @mediaNewPlaylist.
  ///
  /// In en, this message translates to:
  /// **'New playlist'**
  String get mediaNewPlaylist;

  /// No description provided for @mediaPlaylists.
  ///
  /// In en, this message translates to:
  /// **'Playlists'**
  String get mediaPlaylists;

  /// No description provided for @mediaAddToPlaylist.
  ///
  /// In en, this message translates to:
  /// **'Add to playlist'**
  String get mediaAddToPlaylist;

  /// No description provided for @mediaAddedToPlaylist.
  ///
  /// In en, this message translates to:
  /// **'Added to playlist'**
  String get mediaAddedToPlaylist;

  /// No description provided for @mediaRemoveLocal.
  ///
  /// In en, this message translates to:
  /// **'Remove local copy'**
  String get mediaRemoveLocal;

  /// No description provided for @mediaRemoveLocalBody.
  ///
  /// In en, this message translates to:
  /// **'This removes the imported copy from this identity’s library, not the original file or any cloud or channel media.'**
  String get mediaRemoveLocalBody;

  /// No description provided for @mediaUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Media is unavailable'**
  String get mediaUnavailable;

  /// No description provided for @mediaUpdateFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not update the media library.'**
  String get mediaUpdateFailed;

  /// No description provided for @mediaPlayAll.
  ///
  /// In en, this message translates to:
  /// **'Play playlist'**
  String get mediaPlayAll;

  /// No description provided for @mediaEditPlaylist.
  ///
  /// In en, this message translates to:
  /// **'Edit playlist'**
  String get mediaEditPlaylist;

  /// No description provided for @mediaSomeUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Some entries are not currently available or loaded.'**
  String get mediaSomeUnavailable;

  /// No description provided for @mediaImporting.
  ///
  /// In en, this message translates to:
  /// **'Importing a private copy'**
  String get mediaImporting;

  /// No description provided for @mediaPreparing.
  ///
  /// In en, this message translates to:
  /// **'Preparing media'**
  String get mediaPreparing;

  /// No description provided for @mediaStopWaiting.
  ///
  /// In en, this message translates to:
  /// **'Stop waiting'**
  String get mediaStopWaiting;

  /// No description provided for @mediaSourceError.
  ///
  /// In en, this message translates to:
  /// **'Some sources could not be read.'**
  String get mediaSourceError;

  /// No description provided for @mediaRetry.
  ///
  /// In en, this message translates to:
  /// **'Retry'**
  String get mediaRetry;

  /// No description provided for @mediaEmpty.
  ///
  /// In en, this message translates to:
  /// **'No media in this selection.'**
  String get mediaEmpty;

  /// No description provided for @mediaLoadOlder.
  ///
  /// In en, this message translates to:
  /// **'Load older channel posts'**
  String get mediaLoadOlder;

  /// No description provided for @mediaAddFavorite.
  ///
  /// In en, this message translates to:
  /// **'Add to favorites'**
  String get mediaAddFavorite;

  /// No description provided for @mediaRemoveFavorite.
  ///
  /// In en, this message translates to:
  /// **'Remove from favorites'**
  String get mediaRemoveFavorite;

  /// No description provided for @mediaDeletePlaylist.
  ///
  /// In en, this message translates to:
  /// **'Delete playlist'**
  String get mediaDeletePlaylist;

  /// No description provided for @mediaDeletePlaylistBody.
  ///
  /// In en, this message translates to:
  /// **'Only the list is removed. Its media files are kept.'**
  String get mediaDeletePlaylistBody;

  /// No description provided for @mediaPlaybackSettings.
  ///
  /// In en, this message translates to:
  /// **'Playback settings'**
  String get mediaPlaybackSettings;

  /// No description provided for @mediaPlaybackSpeed.
  ///
  /// In en, this message translates to:
  /// **'Speed'**
  String get mediaPlaybackSpeed;

  /// No description provided for @mediaPlaybackVolume.
  ///
  /// In en, this message translates to:
  /// **'Volume'**
  String get mediaPlaybackVolume;

  /// No description provided for @mediaAudioTrack.
  ///
  /// In en, this message translates to:
  /// **'Audio track'**
  String get mediaAudioTrack;

  /// No description provided for @mediaTrackNumber.
  ///
  /// In en, this message translates to:
  /// **'Track {number}'**
  String mediaTrackNumber(int number);

  /// No description provided for @mediaSubtitles.
  ///
  /// In en, this message translates to:
  /// **'Subtitles'**
  String get mediaSubtitles;

  /// No description provided for @mediaSubtitlesOff.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get mediaSubtitlesOff;

  /// No description provided for @mediaLoadSubtitles.
  ///
  /// In en, this message translates to:
  /// **'Open subtitles (SRT, VTT)'**
  String get mediaLoadSubtitles;

  /// No description provided for @mediaSubtitleFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not read the subtitle file. Use a UTF-8 SRT or VTT file up to 2 MB.'**
  String get mediaSubtitleFailed;

  /// No description provided for @mediaPlaybackSettingFailed.
  ///
  /// In en, this message translates to:
  /// **'The player could not apply a playback setting.'**
  String get mediaPlaybackSettingFailed;

  /// No description provided for @mediaFullView.
  ///
  /// In en, this message translates to:
  /// **'Expand player'**
  String get mediaFullView;

  /// No description provided for @mediaExitFullView.
  ///
  /// In en, this message translates to:
  /// **'Exit expanded view'**
  String get mediaExitFullView;

  /// No description provided for @mediaShuffle.
  ///
  /// In en, this message translates to:
  /// **'Shuffle'**
  String get mediaShuffle;

  /// No description provided for @mediaShuffleBody.
  ///
  /// In en, this message translates to:
  /// **'Mix upcoming items. The current item stays in place.'**
  String get mediaShuffleBody;

  /// No description provided for @mediaRepeat.
  ///
  /// In en, this message translates to:
  /// **'Repeat'**
  String get mediaRepeat;

  /// No description provided for @mediaRepeatOff.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get mediaRepeatOff;

  /// No description provided for @mediaRepeatAll.
  ///
  /// In en, this message translates to:
  /// **'Entire queue'**
  String get mediaRepeatAll;

  /// No description provided for @mediaRepeatOne.
  ///
  /// In en, this message translates to:
  /// **'Current item'**
  String get mediaRepeatOne;

  /// No description provided for @mediaSort.
  ///
  /// In en, this message translates to:
  /// **'Sort library'**
  String get mediaSort;

  /// No description provided for @mediaSortRecent.
  ///
  /// In en, this message translates to:
  /// **'Most recent'**
  String get mediaSortRecent;

  /// No description provided for @mediaSortTitle.
  ///
  /// In en, this message translates to:
  /// **'By title'**
  String get mediaSortTitle;

  /// No description provided for @mediaSortSize.
  ///
  /// In en, this message translates to:
  /// **'By size'**
  String get mediaSortSize;

  /// No description provided for @mediaLibrarySettings.
  ///
  /// In en, this message translates to:
  /// **'Library settings'**
  String get mediaLibrarySettings;

  /// No description provided for @mediaQueue.
  ///
  /// In en, this message translates to:
  /// **'Playback queue'**
  String get mediaQueue;

  /// No description provided for @mediaNowPlaying.
  ///
  /// In en, this message translates to:
  /// **'Now playing'**
  String get mediaNowPlaying;

  /// No description provided for @mediaPlayNow.
  ///
  /// In en, this message translates to:
  /// **'Play now'**
  String get mediaPlayNow;

  /// No description provided for @mediaPrevious.
  ///
  /// In en, this message translates to:
  /// **'Previous'**
  String get mediaPrevious;

  /// No description provided for @mediaNext.
  ///
  /// In en, this message translates to:
  /// **'Next'**
  String get mediaNext;

  /// No description provided for @mediaResumeQueue.
  ///
  /// In en, this message translates to:
  /// **'Continue saved queue'**
  String get mediaResumeQueue;

  /// No description provided for @mediaClearQueue.
  ///
  /// In en, this message translates to:
  /// **'Clear saved queue'**
  String get mediaClearQueue;

  /// No description provided for @mediaAddToQueue.
  ///
  /// In en, this message translates to:
  /// **'Add to queue'**
  String get mediaAddToQueue;

  /// No description provided for @mediaPlayNext.
  ///
  /// In en, this message translates to:
  /// **'Play next'**
  String get mediaPlayNext;

  /// No description provided for @mediaAddedToQueue.
  ///
  /// In en, this message translates to:
  /// **'Added to queue'**
  String get mediaAddedToQueue;

  /// No description provided for @mediaQueueSelected.
  ///
  /// In en, this message translates to:
  /// **'Selected item'**
  String get mediaQueueSelected;

  /// No description provided for @mediaQueueLimit.
  ///
  /// In en, this message translates to:
  /// **'Choose up to {number} items for one queue. Narrow the selection or use a playlist.'**
  String mediaQueueLimit(int number);

  /// No description provided for @mediaCreatorStudio.
  ///
  /// In en, this message translates to:
  /// **'Creator studio'**
  String get mediaCreatorStudio;

  /// No description provided for @mediaPublishVideo.
  ///
  /// In en, this message translates to:
  /// **'Publish video'**
  String get mediaPublishVideo;

  /// No description provided for @mediaCreatorAdvanced.
  ///
  /// In en, this message translates to:
  /// **'Advanced video options'**
  String get mediaCreatorAdvanced;

  /// No description provided for @mediaAddCover.
  ///
  /// In en, this message translates to:
  /// **'Add cover'**
  String get mediaAddCover;

  /// No description provided for @mediaReplaceCover.
  ///
  /// In en, this message translates to:
  /// **'Replace cover'**
  String get mediaReplaceCover;

  /// No description provided for @mediaCover.
  ///
  /// In en, this message translates to:
  /// **'Cover'**
  String get mediaCover;

  /// No description provided for @mediaAddSubtitleTrack.
  ///
  /// In en, this message translates to:
  /// **'Add subtitles (SRT, VTT)'**
  String get mediaAddSubtitleTrack;

  /// No description provided for @mediaSubtitleTrackCount.
  ///
  /// In en, this message translates to:
  /// **'Subtitle tracks: {number}'**
  String mediaSubtitleTrackCount(int number);

  /// No description provided for @mediaVideoTags.
  ///
  /// In en, this message translates to:
  /// **'Categories and tags'**
  String get mediaVideoTags;

  /// No description provided for @mediaVideoTagsHint.
  ///
  /// In en, this message translates to:
  /// **'Separate up to 12 tags with commas. They appear as hashtags in the description.'**
  String get mediaVideoTagsHint;

  /// No description provided for @mediaTagInvalid.
  ///
  /// In en, this message translates to:
  /// **'Check the tags: up to 12, letters, numbers, underscores or hyphens.'**
  String get mediaTagInvalid;

  /// No description provided for @mediaSupplementFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not attach the cover or subtitles. Check the file format, size and access.'**
  String get mediaSupplementFailed;

  /// No description provided for @mediaVideoRequired.
  ///
  /// In en, this message translates to:
  /// **'Select one primary video file.'**
  String get mediaVideoRequired;

  /// No description provided for @mediaInvalidVideoSupplements.
  ///
  /// In en, this message translates to:
  /// **'A cover and subtitle tracks belong to one video publication. Select one video or remove the extra attachments.'**
  String get mediaInvalidVideoSupplements;

  /// No description provided for @mediaCreatorAudioHint.
  ///
  /// In en, this message translates to:
  /// **'For multiple audio languages, upload a video file containing the audio tracks. The viewer can select tracks on supported players.'**
  String get mediaCreatorAudioHint;

  /// No description provided for @mediaCreatorChannelHint.
  ///
  /// In en, this message translates to:
  /// **'Choose a channel to manage your videos. Its access rules determine who can publish and who can view them.'**
  String get mediaCreatorChannelHint;

  /// No description provided for @mediaCreatorNoChannels.
  ///
  /// In en, this message translates to:
  /// **'You have no member channels yet.'**
  String get mediaCreatorNoChannels;

  /// No description provided for @mediaMembersOnly.
  ///
  /// In en, this message translates to:
  /// **'Members only'**
  String get mediaMembersOnly;

  /// No description provided for @mediaAudienceUnknown.
  ///
  /// In en, this message translates to:
  /// **'Audience unknown'**
  String get mediaAudienceUnknown;

  /// No description provided for @mediaCreatorCanPublish.
  ///
  /// In en, this message translates to:
  /// **'Can publish'**
  String get mediaCreatorCanPublish;

  /// No description provided for @mediaCreatorManageOnly.
  ///
  /// In en, this message translates to:
  /// **'View own publications'**
  String get mediaCreatorManageOnly;

  /// No description provided for @mediaSubtitleUnavailable.
  ///
  /// In en, this message translates to:
  /// **'This subtitle track could not be loaded.'**
  String get mediaSubtitleUnavailable;

  /// No description provided for @mediaLoadingSubtitles.
  ///
  /// In en, this message translates to:
  /// **'Loading subtitles'**
  String get mediaLoadingSubtitles;

  /// No description provided for @mediaVideoComments.
  ///
  /// In en, this message translates to:
  /// **'Comments'**
  String get mediaVideoComments;

  /// No description provided for @mediaOpenChannel.
  ///
  /// In en, this message translates to:
  /// **'Open channel'**
  String get mediaOpenChannel;

  /// No description provided for @mediaAllTopics.
  ///
  /// In en, this message translates to:
  /// **'All topics'**
  String get mediaAllTopics;

  /// No description provided for @mediaVideoDetails.
  ///
  /// In en, this message translates to:
  /// **'Video details'**
  String get mediaVideoDetails;

  /// No description provided for @navMenuTiles.
  ///
  /// In en, this message translates to:
  /// **'Menu'**
  String get navMenuTiles;

  /// No description provided for @cloudTitle.
  ///
  /// In en, this message translates to:
  /// **'Personal cloud'**
  String get cloudTitle;

  /// No description provided for @cloudUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Cloud sync is unavailable until the node is ready'**
  String get cloudUnavailable;

  /// No description provided for @cloudEmpty.
  ///
  /// In en, this message translates to:
  /// **'Your cloud is empty'**
  String get cloudEmpty;

  /// No description provided for @cloudEmptyHint.
  ///
  /// In en, this message translates to:
  /// **'Files and notes are encrypted locally and replicated only between your own linked devices.'**
  String get cloudEmptyHint;

  /// No description provided for @cloudAdd.
  ///
  /// In en, this message translates to:
  /// **'Add to cloud'**
  String get cloudAdd;

  /// No description provided for @cloudAddFile.
  ///
  /// In en, this message translates to:
  /// **'Add file'**
  String get cloudAddFile;

  /// No description provided for @cloudAddNote.
  ///
  /// In en, this message translates to:
  /// **'New note'**
  String get cloudAddNote;

  /// No description provided for @cloudImported.
  ///
  /// In en, this message translates to:
  /// **'File added to your cloud'**
  String get cloudImported;

  /// No description provided for @cloudImportFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not import the file'**
  String get cloudImportFailed;

  /// No description provided for @cloudLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not load the cloud index'**
  String get cloudLoadFailed;

  /// No description provided for @cloudIndexUnreadable.
  ///
  /// In en, this message translates to:
  /// **'The saved index is incomplete or contains records this version cannot read.'**
  String get cloudIndexUnreadable;

  /// No description provided for @cloudReplication.
  ///
  /// In en, this message translates to:
  /// **'Keep on this device'**
  String get cloudReplication;

  /// No description provided for @cloudModeAll.
  ///
  /// In en, this message translates to:
  /// **'Everything'**
  String get cloudModeAll;

  /// No description provided for @cloudModeSelected.
  ///
  /// In en, this message translates to:
  /// **'Selected'**
  String get cloudModeSelected;

  /// No description provided for @cloudModeIndex.
  ///
  /// In en, this message translates to:
  /// **'Index only'**
  String get cloudModeIndex;

  /// No description provided for @cloudModeAllHint.
  ///
  /// In en, this message translates to:
  /// **'Automatically download every cloud item'**
  String get cloudModeAllHint;

  /// No description provided for @cloudModeSelectedHint.
  ///
  /// In en, this message translates to:
  /// **'Automatically download only files and notes marked in their menus to this device'**
  String get cloudModeSelectedHint;

  /// No description provided for @cloudModeIndexHint.
  ///
  /// In en, this message translates to:
  /// **'Show the index and download only on demand'**
  String get cloudModeIndexHint;

  /// No description provided for @cloudLocal.
  ///
  /// In en, this message translates to:
  /// **'on this device'**
  String get cloudLocal;

  /// No description provided for @cloudRemote.
  ///
  /// In en, this message translates to:
  /// **'in cloud'**
  String get cloudRemote;

  /// No description provided for @cloudChangedElsewhere.
  ///
  /// In en, this message translates to:
  /// **'changed on another device'**
  String get cloudChangedElsewhere;

  /// No description provided for @cloudUsage.
  ///
  /// In en, this message translates to:
  /// **'Storage used'**
  String get cloudUsage;

  /// No description provided for @cloudUsageOnThisDevice.
  ///
  /// In en, this message translates to:
  /// **'On this device'**
  String get cloudUsageOnThisDevice;

  /// No description provided for @cloudUsageInCloud.
  ///
  /// In en, this message translates to:
  /// **'Everything in the index'**
  String get cloudUsageInCloud;

  /// No description provided for @cloudUsageByDevice.
  ///
  /// In en, this message translates to:
  /// **'By device'**
  String get cloudUsageByDevice;

  /// No description provided for @cloudUsageThisDevice.
  ///
  /// In en, this message translates to:
  /// **'this device'**
  String get cloudUsageThisDevice;

  /// No description provided for @cloudUsageItems.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{no items} =1{1 item} other{{count} items}}'**
  String cloudUsageItems(int count);

  /// No description provided for @cloudUsageNotHeldHere.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{everything is here} =1{1 item is not held here} other{{count} items are not held here}}'**
  String cloudUsageNotHeldHere(int count);

  /// No description provided for @cloudReplicas.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{no verified copies} =1{1 verified copy} other{{count} verified copies}}'**
  String cloudReplicas(int count);

  /// No description provided for @cloudDownload.
  ///
  /// In en, this message translates to:
  /// **'Download to this device'**
  String get cloudDownload;

  /// No description provided for @cloudExport.
  ///
  /// In en, this message translates to:
  /// **'Save to a file…'**
  String get cloudExport;

  /// No description provided for @cloudExportDone.
  ///
  /// In en, this message translates to:
  /// **'File saved'**
  String get cloudExportDone;

  /// No description provided for @cloudExportFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not save the file'**
  String get cloudExportFailed;

  /// No description provided for @cloudShare.
  ///
  /// In en, this message translates to:
  /// **'Share with contact'**
  String get cloudShare;

  /// No description provided for @cloudShareTitle.
  ///
  /// In en, this message translates to:
  /// **'Share with'**
  String get cloudShareTitle;

  /// No description provided for @cloudNoContacts.
  ///
  /// In en, this message translates to:
  /// **'No accepted contacts to share with'**
  String get cloudNoContacts;

  /// No description provided for @cloudShared.
  ///
  /// In en, this message translates to:
  /// **'File shared'**
  String get cloudShared;

  /// No description provided for @cloudShareFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not share the file'**
  String get cloudShareFailed;

  /// No description provided for @cloudPublicLink.
  ///
  /// In en, this message translates to:
  /// **'Private link'**
  String get cloudPublicLink;

  /// No description provided for @cloudPublicCopy.
  ///
  /// In en, this message translates to:
  /// **'Copy link'**
  String get cloudPublicCopy;

  /// No description provided for @cloudPublicCopied.
  ///
  /// In en, this message translates to:
  /// **'Private link copied'**
  String get cloudPublicCopied;

  /// No description provided for @cloudPublicRevoke.
  ///
  /// In en, this message translates to:
  /// **'Revoke link'**
  String get cloudPublicRevoke;

  /// No description provided for @cloudPublicRevoked.
  ///
  /// In en, this message translates to:
  /// **'Link revoked; existing downloads cannot be erased'**
  String get cloudPublicRevoked;

  /// No description provided for @cloudPublicFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not create the private link'**
  String get cloudPublicFailed;

  /// No description provided for @cloudShareLookupFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not load the existing sharing links. No new link was created.'**
  String get cloudShareLookupFailed;

  /// No description provided for @cloudFolderShareRefreshFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not confirm the folder update. Its previous shared contents may still be available.'**
  String get cloudFolderShareRefreshFailed;

  /// No description provided for @cloudShareCreatedCopyUnconfirmed.
  ///
  /// In en, this message translates to:
  /// **'The link was created, but copying was not confirmed. Open sharing again to copy or revoke it.'**
  String get cloudShareCreatedCopyUnconfirmed;

  /// No description provided for @cloudShareHistoryUnconfirmed.
  ///
  /// In en, this message translates to:
  /// **'The link is saved on this device, but its recovery and synchronization record was not confirmed. Open sharing again to retry saving it.'**
  String get cloudShareHistoryUnconfirmed;

  /// No description provided for @cloudShareCleanupPending.
  ///
  /// In en, this message translates to:
  /// **'Cleanup of local share records is not yet confirmed. It can be retried during a later synchronization.'**
  String get cloudShareCleanupPending;

  /// No description provided for @cloudShareHostingPending.
  ///
  /// In en, this message translates to:
  /// **'This link is saved, but hosting on this device is not ready. Availability from other devices has not been verified.'**
  String get cloudShareHostingPending;

  /// No description provided for @cloudShareHostingNeedsRefresh.
  ///
  /// In en, this message translates to:
  /// **'The saved folder listing is not being served. Refresh the shared folder to publish its contents again.'**
  String get cloudShareHostingNeedsRefresh;

  /// No description provided for @cloudShareHostingExpired.
  ///
  /// In en, this message translates to:
  /// **'This link has expired. Revoke it and create a new one.'**
  String get cloudShareHostingExpired;

  /// No description provided for @cloudPublicImport.
  ///
  /// In en, this message translates to:
  /// **'Open private link'**
  String get cloudPublicImport;

  /// No description provided for @cloudPublicPasteHint.
  ///
  /// In en, this message translates to:
  /// **'Paste an xveil://cloud link'**
  String get cloudPublicPasteHint;

  /// No description provided for @cloudPublicOpenFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not open or verify the private link'**
  String get cloudPublicOpenFailed;

  /// No description provided for @cloudSelect.
  ///
  /// In en, this message translates to:
  /// **'Auto-download to this device'**
  String get cloudSelect;

  /// No description provided for @cloudUnselect.
  ///
  /// In en, this message translates to:
  /// **'Stop auto-downloading to this device'**
  String get cloudUnselect;

  /// No description provided for @cloudSelectHelp.
  ///
  /// In en, this message translates to:
  /// **'Applies in Selected mode. Turning it off does not delete files already downloaded.'**
  String get cloudSelectHelp;

  /// No description provided for @cloudVerify.
  ///
  /// In en, this message translates to:
  /// **'Verify and repair'**
  String get cloudVerify;

  /// No description provided for @cloudVerifyOk.
  ///
  /// In en, this message translates to:
  /// **'Local cloud files passed verification'**
  String get cloudVerifyOk;

  /// No description provided for @cloudVerifyFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not verify cloud files. {reason}'**
  String cloudVerifyFailed(String reason);

  /// No description provided for @cloudManifestUnavailable.
  ///
  /// In en, this message translates to:
  /// **'The data needed to verify the local file is missing or damaged.'**
  String get cloudManifestUnavailable;

  /// No description provided for @cloudRepairStarted.
  ///
  /// In en, this message translates to:
  /// **'Repair requested for {count} damaged files'**
  String cloudRepairStarted(int count);

  /// No description provided for @cloudDelete.
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get cloudDelete;

  /// No description provided for @cloudDeleteTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete from your cloud?'**
  String get cloudDeleteTitle;

  /// No description provided for @cloudDeleteBody.
  ///
  /// In en, this message translates to:
  /// **'The item will disappear from every linked device. This device keeps it in the trash until you empty it.'**
  String get cloudDeleteBody;

  /// No description provided for @cloudStorageUpdateFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not update cloud storage. {reason}'**
  String cloudStorageUpdateFailed(String reason);

  /// No description provided for @cloudTrash.
  ///
  /// In en, this message translates to:
  /// **'Trash'**
  String get cloudTrash;

  /// No description provided for @cloudTrashEmptyState.
  ///
  /// In en, this message translates to:
  /// **'The trash is empty'**
  String get cloudTrashEmptyState;

  /// No description provided for @cloudTrashHint.
  ///
  /// In en, this message translates to:
  /// **'Deleted items stay on this device until the trash is emptied. Other devices already see them as gone.'**
  String get cloudTrashHint;

  /// No description provided for @cloudTrashRestore.
  ///
  /// In en, this message translates to:
  /// **'Restore'**
  String get cloudTrashRestore;

  /// No description provided for @cloudTrashDeleteForever.
  ///
  /// In en, this message translates to:
  /// **'Delete forever'**
  String get cloudTrashDeleteForever;

  /// No description provided for @cloudTrashEmptyAction.
  ///
  /// In en, this message translates to:
  /// **'Empty trash'**
  String get cloudTrashEmptyAction;

  /// No description provided for @cloudTrashRestored.
  ///
  /// In en, this message translates to:
  /// **'Restored “{name}”'**
  String cloudTrashRestored(String name);

  /// No description provided for @cloudTrashEmptied.
  ///
  /// In en, this message translates to:
  /// **'Trash emptied'**
  String get cloudTrashEmptied;

  /// No description provided for @cloudSharedEmpty.
  ///
  /// In en, this message translates to:
  /// **'No files in this shared folder yet'**
  String get cloudSharedEmpty;

  /// No description provided for @cloudSharedAddFile.
  ///
  /// In en, this message translates to:
  /// **'Add a file from your cloud'**
  String get cloudSharedAddFile;

  /// No description provided for @cloudSharedAddEmpty.
  ///
  /// In en, this message translates to:
  /// **'No local cloud files available to share'**
  String get cloudSharedAddEmpty;

  /// No description provided for @cloudSharedFetch.
  ///
  /// In en, this message translates to:
  /// **'Download'**
  String get cloudSharedFetch;

  /// No description provided for @cloudSharedFetchFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not download the file'**
  String get cloudSharedFetchFailed;

  /// No description provided for @cloudPublicDirPublish.
  ///
  /// In en, this message translates to:
  /// **'Publish under my nickname'**
  String get cloudPublicDirPublish;

  /// No description provided for @cloudPublicDirWarning.
  ///
  /// In en, this message translates to:
  /// **'Anyone who knows your nickname will see this folder and that it belongs to you. This is public and tied to your identity — unlike a one-off share link. New files you add to the folder become visible too.'**
  String get cloudPublicDirWarning;

  /// No description provided for @cloudPublicDirConfirm.
  ///
  /// In en, this message translates to:
  /// **'Publish publicly'**
  String get cloudPublicDirConfirm;

  /// No description provided for @cloudPublicDirPublished.
  ///
  /// In en, this message translates to:
  /// **'Folder published under your nickname'**
  String get cloudPublicDirPublished;

  /// No description provided for @cloudPublicDirFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not publish the directory'**
  String get cloudPublicDirFailed;

  /// No description provided for @cloudPublicDirOpen.
  ///
  /// In en, this message translates to:
  /// **'Open a public directory'**
  String get cloudPublicDirOpen;

  /// No description provided for @cloudPublicDirNicknameHint.
  ///
  /// In en, this message translates to:
  /// **'nickname'**
  String get cloudPublicDirNicknameHint;

  /// No description provided for @cloudPublicDirResolve.
  ///
  /// In en, this message translates to:
  /// **'Open'**
  String get cloudPublicDirResolve;

  /// No description provided for @cloudPublicDirNotFound.
  ///
  /// In en, this message translates to:
  /// **'No public directory for that nickname'**
  String get cloudPublicDirNotFound;

  /// No description provided for @cloudPublicDirUnpublish.
  ///
  /// In en, this message translates to:
  /// **'Stop publishing'**
  String get cloudPublicDirUnpublish;

  /// No description provided for @cloudPublicDirUnpublished.
  ///
  /// In en, this message translates to:
  /// **'Directory unpublished'**
  String get cloudPublicDirUnpublished;

  /// No description provided for @cloudPublicDirStateUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Could not read the saved public directory. No new directory state was written.'**
  String get cloudPublicDirStateUnavailable;

  /// No description provided for @cloudPublicDirWithdrawPending.
  ///
  /// In en, this message translates to:
  /// **'Withdrawal of the public directory is not yet confirmed. Try again before deleting the folder.'**
  String get cloudPublicDirWithdrawPending;

  /// No description provided for @cloudPublicDirPublishPending.
  ///
  /// In en, this message translates to:
  /// **'Publication is pending confirmation. The link is saved and the app will retry.'**
  String get cloudPublicDirPublishPending;

  /// No description provided for @cloudPublicDirCleanupPending.
  ///
  /// In en, this message translates to:
  /// **'The previous directory link has not yet been withdrawn. Its cleanup will be retried.'**
  String get cloudPublicDirCleanupPending;

  /// No description provided for @cloudNewFolder.
  ///
  /// In en, this message translates to:
  /// **'New folder'**
  String get cloudNewFolder;

  /// No description provided for @cloudFolderNameHint.
  ///
  /// In en, this message translates to:
  /// **'Folder name'**
  String get cloudFolderNameHint;

  /// No description provided for @cloudFolderCreate.
  ///
  /// In en, this message translates to:
  /// **'Create'**
  String get cloudFolderCreate;

  /// No description provided for @cloudFolderRename.
  ///
  /// In en, this message translates to:
  /// **'Rename folder'**
  String get cloudFolderRename;

  /// No description provided for @cloudFolderDelete.
  ///
  /// In en, this message translates to:
  /// **'Delete folder'**
  String get cloudFolderDelete;

  /// No description provided for @cloudFolderDeleteTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete folder \"{name}\"?'**
  String cloudFolderDeleteTitle(String name);

  /// No description provided for @cloudFolderDeleteBody.
  ///
  /// In en, this message translates to:
  /// **'Everything inside moves up to the nearest remaining folder. Nothing is deleted from your cloud.'**
  String get cloudFolderDeleteBody;

  /// No description provided for @cloudMoveFolder.
  ///
  /// In en, this message translates to:
  /// **'Move folder'**
  String get cloudMoveFolder;

  /// No description provided for @cloudStorageRoot.
  ///
  /// In en, this message translates to:
  /// **'Storage'**
  String get cloudStorageRoot;

  /// No description provided for @cloudFolderShare.
  ///
  /// In en, this message translates to:
  /// **'Share folder link'**
  String get cloudFolderShare;

  /// No description provided for @cloudFolderShareCreated.
  ///
  /// In en, this message translates to:
  /// **'Folder link copied'**
  String get cloudFolderShareCreated;

  /// No description provided for @cloudFolderShareEmpty.
  ///
  /// In en, this message translates to:
  /// **'This folder has no downloaded files to share yet'**
  String get cloudFolderShareEmpty;

  /// No description provided for @cloudFolderShareFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not create the folder link'**
  String get cloudFolderShareFailed;

  /// No description provided for @cloudFolderShareExisting.
  ///
  /// In en, this message translates to:
  /// **'Folder link'**
  String get cloudFolderShareExisting;

  /// No description provided for @cloudFolderShareRevoke.
  ///
  /// In en, this message translates to:
  /// **'Revoke link'**
  String get cloudFolderShareRevoke;

  /// No description provided for @cloudFolderShareRevoked.
  ///
  /// In en, this message translates to:
  /// **'Folder link revoked'**
  String get cloudFolderShareRevoked;

  /// No description provided for @cloudFolderShareRefresh.
  ///
  /// In en, this message translates to:
  /// **'Update shared contents'**
  String get cloudFolderShareRefresh;

  /// No description provided for @cloudFolderShareRefreshed.
  ///
  /// In en, this message translates to:
  /// **'Shared folder updated'**
  String get cloudFolderShareRefreshed;

  /// No description provided for @cloudFolderOpen.
  ///
  /// In en, this message translates to:
  /// **'Open folder link'**
  String get cloudFolderOpen;

  /// No description provided for @cloudFolderOpenHint.
  ///
  /// In en, this message translates to:
  /// **'Paste an xveil://cloud folder link'**
  String get cloudFolderOpenHint;

  /// No description provided for @cloudFolderOpenTitle.
  ///
  /// In en, this message translates to:
  /// **'Shared folder'**
  String get cloudFolderOpenTitle;

  /// No description provided for @cloudFolderOpenFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not open the folder link'**
  String get cloudFolderOpenFailed;

  /// No description provided for @cloudFolderFileDownload.
  ///
  /// In en, this message translates to:
  /// **'Download'**
  String get cloudFolderFileDownload;

  /// No description provided for @cloudFolderFileDownloaded.
  ///
  /// In en, this message translates to:
  /// **'Saved to your cloud'**
  String get cloudFolderFileDownloaded;

  /// No description provided for @cloudFolderFileFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not download the file'**
  String get cloudFolderFileFailed;

  /// No description provided for @cloudFolderEmpty.
  ///
  /// In en, this message translates to:
  /// **'This folder is empty'**
  String get cloudFolderEmpty;

  /// No description provided for @cloudFolderItems.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{empty} =1{1 item} other{{count} items}}'**
  String cloudFolderItems(int count);

  /// No description provided for @cloudMoveToFolder.
  ///
  /// In en, this message translates to:
  /// **'Move to folder'**
  String get cloudMoveToFolder;

  /// No description provided for @cloudMoveToRoot.
  ///
  /// In en, this message translates to:
  /// **'Storage root'**
  String get cloudMoveToRoot;

  /// No description provided for @cloudFolderMoved.
  ///
  /// In en, this message translates to:
  /// **'Document moved'**
  String get cloudFolderMoved;

  /// No description provided for @cloudRename.
  ///
  /// In en, this message translates to:
  /// **'Rename'**
  String get cloudRename;

  /// No description provided for @cloudRenameHint.
  ///
  /// In en, this message translates to:
  /// **'File name'**
  String get cloudRenameHint;

  /// No description provided for @cloudSearch.
  ///
  /// In en, this message translates to:
  /// **'Search'**
  String get cloudSearch;

  /// No description provided for @cloudSearchHint.
  ///
  /// In en, this message translates to:
  /// **'Search in storage'**
  String get cloudSearchHint;

  /// No description provided for @cloudSearchEmpty.
  ///
  /// In en, this message translates to:
  /// **'Nothing found'**
  String get cloudSearchEmpty;

  /// No description provided for @cloudSettings.
  ///
  /// In en, this message translates to:
  /// **'Cloud settings'**
  String get cloudSettings;

  /// No description provided for @cloudSyncRouteHint.
  ///
  /// In en, this message translates to:
  /// **'File and note contents need a direct connection or a Veil relay. Nostr can help linked devices find each other. To check a connection, open the other device’s menu.'**
  String get cloudSyncRouteHint;

  /// No description provided for @cloudSort.
  ///
  /// In en, this message translates to:
  /// **'Sort'**
  String get cloudSort;

  /// No description provided for @cloudSortByName.
  ///
  /// In en, this message translates to:
  /// **'By name'**
  String get cloudSortByName;

  /// No description provided for @cloudSortByDate.
  ///
  /// In en, this message translates to:
  /// **'By date'**
  String get cloudSortByDate;

  /// No description provided for @cloudSortBySize.
  ///
  /// In en, this message translates to:
  /// **'By size'**
  String get cloudSortBySize;

  /// No description provided for @cloudSelectedCount.
  ///
  /// In en, this message translates to:
  /// **'{count} selected'**
  String cloudSelectedCount(int count);

  /// No description provided for @cloudBulkDeleteTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete {count, plural, =1{1 item} other{{count} items}} from your cloud?'**
  String cloudBulkDeleteTitle(int count);

  /// No description provided for @cloudFolderEmptyHint.
  ///
  /// In en, this message translates to:
  /// **'Notes and files you create here will stay in this folder.'**
  String get cloudFolderEmptyHint;

  /// No description provided for @cloudSingleCopy.
  ///
  /// In en, this message translates to:
  /// **'single copy'**
  String get cloudSingleCopy;

  /// No description provided for @cloudNoteNew.
  ///
  /// In en, this message translates to:
  /// **'New note'**
  String get cloudNoteNew;

  /// No description provided for @cloudNoteEdit.
  ///
  /// In en, this message translates to:
  /// **'Edit note'**
  String get cloudNoteEdit;

  /// No description provided for @cloudNoteTitleHint.
  ///
  /// In en, this message translates to:
  /// **'Title'**
  String get cloudNoteTitleHint;

  /// No description provided for @cloudNotePreview.
  ///
  /// In en, this message translates to:
  /// **'Preview'**
  String get cloudNotePreview;

  /// No description provided for @cloudNoteEditAction.
  ///
  /// In en, this message translates to:
  /// **'Edit'**
  String get cloudNoteEditAction;

  /// No description provided for @cloudNoteBodyHint.
  ///
  /// In en, this message translates to:
  /// **'Write a private note…'**
  String get cloudNoteBodyHint;

  /// No description provided for @cloudNoteSave.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get cloudNoteSave;

  /// No description provided for @cloudNoteDiscardTitle.
  ///
  /// In en, this message translates to:
  /// **'Discard changes?'**
  String get cloudNoteDiscardTitle;

  /// No description provided for @cloudNoteDiscardBody.
  ///
  /// In en, this message translates to:
  /// **'Your unsaved changes to this note will be lost.'**
  String get cloudNoteDiscardBody;

  /// No description provided for @cloudNoteDiscard.
  ///
  /// In en, this message translates to:
  /// **'Discard changes'**
  String get cloudNoteDiscard;

  /// No description provided for @cloudNoteLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not load or verify the note'**
  String get cloudNoteLoadFailed;

  /// No description provided for @cloudNoteSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not save the note'**
  String get cloudNoteSaveFailed;

  /// No description provided for @cloudNoteTitleRequired.
  ///
  /// In en, this message translates to:
  /// **'Enter a title'**
  String get cloudNoteTitleRequired;

  /// No description provided for @cloudNoteTooLarge.
  ///
  /// In en, this message translates to:
  /// **'The note is too large (maximum 1 MiB)'**
  String get cloudNoteTooLarge;

  /// No description provided for @cloudNoteConflictTitle.
  ///
  /// In en, this message translates to:
  /// **'This note changed on another device'**
  String get cloudNoteConflictTitle;

  /// No description provided for @cloudNoteConflictBody.
  ///
  /// In en, this message translates to:
  /// **'Review the current cloud version and merge it with your draft before saving.'**
  String get cloudNoteConflictBody;

  /// No description provided for @cloudNoteRemoteVersion.
  ///
  /// In en, this message translates to:
  /// **'Current cloud version'**
  String get cloudNoteRemoteVersion;

  /// No description provided for @cloudNoteYourDraft.
  ///
  /// In en, this message translates to:
  /// **'Your merged draft'**
  String get cloudNoteYourDraft;

  /// No description provided for @cloudNoteUseRemote.
  ///
  /// In en, this message translates to:
  /// **'Use cloud version'**
  String get cloudNoteUseRemote;

  /// No description provided for @cloudNoteSaveMerged.
  ///
  /// In en, this message translates to:
  /// **'Save merged version'**
  String get cloudNoteSaveMerged;

  /// No description provided for @cloudNoteBranches.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 version} other{{count} offline versions}} preserved'**
  String cloudNoteBranches(int count);

  /// No description provided for @cloudNoteReviewBranches.
  ///
  /// In en, this message translates to:
  /// **'Review versions'**
  String get cloudNoteReviewBranches;

  /// No description provided for @cloudNoteVersion.
  ///
  /// In en, this message translates to:
  /// **'Preserved version {number}'**
  String cloudNoteVersion(int number);

  /// No description provided for @cloudNoteBranchesUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Download every preserved version before merging'**
  String get cloudNoteBranchesUnavailable;

  /// No description provided for @cloudNoteMergeReady.
  ///
  /// In en, this message translates to:
  /// **'Merge prepared — save the note to resolve every version'**
  String get cloudNoteMergeReady;

  /// No description provided for @cloudAttachment.
  ///
  /// In en, this message translates to:
  /// **'Attachment'**
  String get cloudAttachment;

  /// No description provided for @cloudAttachmentMissing.
  ///
  /// In en, this message translates to:
  /// **'Attachment unavailable'**
  String get cloudAttachmentMissing;

  /// No description provided for @cloudAttachmentGone.
  ///
  /// In en, this message translates to:
  /// **'This attachment is no longer in your cloud'**
  String get cloudAttachmentGone;

  /// No description provided for @cloudAttachmentInsert.
  ///
  /// In en, this message translates to:
  /// **'Attach a file'**
  String get cloudAttachmentInsert;

  /// No description provided for @cloudAttachmentPick.
  ///
  /// In en, this message translates to:
  /// **'Attach from your cloud'**
  String get cloudAttachmentPick;

  /// No description provided for @cloudAttachmentUpload.
  ///
  /// In en, this message translates to:
  /// **'Upload a new file…'**
  String get cloudAttachmentUpload;

  /// No description provided for @cloudAttachmentEmpty.
  ///
  /// In en, this message translates to:
  /// **'Nothing in your cloud to attach yet'**
  String get cloudAttachmentEmpty;

  /// No description provided for @cloudAttachmentFetched.
  ///
  /// In en, this message translates to:
  /// **'Attachment downloaded to this device'**
  String get cloudAttachmentFetched;

  /// No description provided for @cloudAttachmentFetchFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not download the attachment'**
  String get cloudAttachmentFetchFailed;

  /// No description provided for @settingsCatAccount.
  ///
  /// In en, this message translates to:
  /// **'Identities & account'**
  String get settingsCatAccount;

  /// No description provided for @settingsCatAccountHint.
  ///
  /// In en, this message translates to:
  /// **'Profile, devices and recovery'**
  String get settingsCatAccountHint;

  /// No description provided for @spaceCallsTitle.
  ///
  /// In en, this message translates to:
  /// **'Space defaults'**
  String get spaceCallsTitle;

  /// No description provided for @identityCallsInherit.
  ///
  /// In en, this message translates to:
  /// **'Use space defaults'**
  String get identityCallsInherit;

  /// No description provided for @identityCallsTitle.
  ///
  /// In en, this message translates to:
  /// **'Incoming calls for this identity'**
  String get identityCallsTitle;

  /// No description provided for @identityCallsDirect.
  ///
  /// In en, this message translates to:
  /// **'Direct calls'**
  String get identityCallsDirect;

  /// No description provided for @identityCallsDirectHint.
  ///
  /// In en, this message translates to:
  /// **'When off, incoming calls are declined.'**
  String get identityCallsDirectHint;

  /// No description provided for @identityCallsGroup.
  ///
  /// In en, this message translates to:
  /// **'Group calls'**
  String get identityCallsGroup;

  /// No description provided for @identityCallsGroupHint.
  ///
  /// In en, this message translates to:
  /// **'You can still join manually when ringing is off.'**
  String get identityCallsGroupHint;

  /// No description provided for @identityCallsRetry.
  ///
  /// In en, this message translates to:
  /// **'Could not load call settings. Retry'**
  String get identityCallsRetry;

  /// No description provided for @identityCallsSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not save changes. Previous settings still apply.'**
  String get identityCallsSaveFailed;

  /// No description provided for @settingsCatPrivacy.
  ///
  /// In en, this message translates to:
  /// **'Privacy'**
  String get settingsCatPrivacy;

  /// No description provided for @settingsCatPrivacyHint.
  ///
  /// In en, this message translates to:
  /// **'Screen lock, quick unlock and calls'**
  String get settingsCatPrivacyHint;

  /// No description provided for @settingsCatChats.
  ///
  /// In en, this message translates to:
  /// **'Chats & notifications'**
  String get settingsCatChats;

  /// No description provided for @settingsCatChatsHint.
  ///
  /// In en, this message translates to:
  /// **'Notifications, reactions and background activity'**
  String get settingsCatChatsHint;

  /// No description provided for @settingsOpenDataFolder.
  ///
  /// In en, this message translates to:
  /// **'Open file location'**
  String get settingsOpenDataFolder;

  /// No description provided for @settingsOpenDataFolderHint.
  ///
  /// In en, this message translates to:
  /// **'The current xVeil profile folder on this computer'**
  String get settingsOpenDataFolderHint;

  /// No description provided for @settingsDataFolderError.
  ///
  /// In en, this message translates to:
  /// **'Could not open the xVeil data folder.'**
  String get settingsDataFolderError;

  /// No description provided for @settingsCatData.
  ///
  /// In en, this message translates to:
  /// **'Data & storage'**
  String get settingsCatData;

  /// No description provided for @settingsCatDataHint.
  ///
  /// In en, this message translates to:
  /// **'Files and free space'**
  String get settingsCatDataHint;

  /// No description provided for @settingsCatAppearanceHint.
  ///
  /// In en, this message translates to:
  /// **'Themes, language and folders'**
  String get settingsCatAppearanceHint;

  /// No description provided for @searchHint.
  ///
  /// In en, this message translates to:
  /// **'Search'**
  String get searchHint;

  /// No description provided for @searchMessagesSection.
  ///
  /// In en, this message translates to:
  /// **'Messages'**
  String get searchMessagesSection;

  /// No description provided for @searchNoResults.
  ///
  /// In en, this message translates to:
  /// **'No results'**
  String get searchNoResults;

  /// No description provided for @chatMsgPin.
  ///
  /// In en, this message translates to:
  /// **'Pin'**
  String get chatMsgPin;

  /// No description provided for @chatMsgUnpin.
  ///
  /// In en, this message translates to:
  /// **'Unpin'**
  String get chatMsgUnpin;

  /// No description provided for @chatPinnedLabel.
  ///
  /// In en, this message translates to:
  /// **'Pinned message'**
  String get chatPinnedLabel;

  /// No description provided for @savedMessages.
  ///
  /// In en, this message translates to:
  /// **'Saved Messages'**
  String get savedMessages;

  /// No description provided for @savedNoteHint.
  ///
  /// In en, this message translates to:
  /// **'Note to self…'**
  String get savedNoteHint;

  /// No description provided for @chatFormatTooltip.
  ///
  /// In en, this message translates to:
  /// **'Formatting'**
  String get chatFormatTooltip;

  /// No description provided for @chatFormatBold.
  ///
  /// In en, this message translates to:
  /// **'Bold'**
  String get chatFormatBold;

  /// No description provided for @chatFormatItalic.
  ///
  /// In en, this message translates to:
  /// **'Italic'**
  String get chatFormatItalic;

  /// No description provided for @chatFormatUnderline.
  ///
  /// In en, this message translates to:
  /// **'Underline'**
  String get chatFormatUnderline;

  /// No description provided for @chatFormatStrike.
  ///
  /// In en, this message translates to:
  /// **'Strikethrough'**
  String get chatFormatStrike;

  /// No description provided for @chatFormatCode.
  ///
  /// In en, this message translates to:
  /// **'Code'**
  String get chatFormatCode;

  /// No description provided for @chatFormatSpoiler.
  ///
  /// In en, this message translates to:
  /// **'Spoiler'**
  String get chatFormatSpoiler;

  /// No description provided for @chatFormatQuote.
  ///
  /// In en, this message translates to:
  /// **'Quote'**
  String get chatFormatQuote;

  /// No description provided for @chatLinkCopied.
  ///
  /// In en, this message translates to:
  /// **'Link copied'**
  String get chatLinkCopied;

  /// No description provided for @chatCodeCopied.
  ///
  /// In en, this message translates to:
  /// **'Code copied'**
  String get chatCodeCopied;

  /// No description provided for @linkDialogTitle.
  ///
  /// In en, this message translates to:
  /// **'Open link?'**
  String get linkDialogTitle;

  /// No description provided for @linkOpen.
  ///
  /// In en, this message translates to:
  /// **'Open'**
  String get linkOpen;

  /// No description provided for @linkCopy.
  ///
  /// In en, this message translates to:
  /// **'Copy'**
  String get linkCopy;

  /// No description provided for @clipboardCopyUnconfirmed.
  ///
  /// In en, this message translates to:
  /// **'Could not confirm copying to the clipboard. Try again.'**
  String get clipboardCopyUnconfirmed;

  /// No description provided for @chatLinkInviteTitle.
  ///
  /// In en, this message translates to:
  /// **'Contact invite'**
  String get chatLinkInviteTitle;

  /// No description provided for @chatLinkInviteAction.
  ///
  /// In en, this message translates to:
  /// **'Add contact'**
  String get chatLinkInviteAction;

  /// No description provided for @chatLinkPeersTitle.
  ///
  /// In en, this message translates to:
  /// **'Network entry nodes'**
  String get chatLinkPeersTitle;

  /// No description provided for @chatLinkPeersAction.
  ///
  /// In en, this message translates to:
  /// **'Add nodes'**
  String get chatLinkPeersAction;

  /// No description provided for @chatLinkDeviceTitle.
  ///
  /// In en, this message translates to:
  /// **'Device link'**
  String get chatLinkDeviceTitle;

  /// No description provided for @chatLinkDeviceBody.
  ///
  /// In en, this message translates to:
  /// **'This link joins a device to an identity. It is not applied from a chat: open Devices and paste it there yourself.'**
  String get chatLinkDeviceBody;

  /// No description provided for @chatLinkDeviceAction.
  ///
  /// In en, this message translates to:
  /// **'Open Devices'**
  String get chatLinkDeviceAction;

  /// No description provided for @chatLinkProxyTitle.
  ///
  /// In en, this message translates to:
  /// **'Shared exit'**
  String get chatLinkProxyTitle;

  /// No description provided for @chatLinkProxyAction.
  ///
  /// In en, this message translates to:
  /// **'Add exit'**
  String get chatLinkProxyAction;

  /// No description provided for @chatLinkProxyBody.
  ///
  /// In en, this message translates to:
  /// **'Traffic you route through this exit is visible to it: it sees where you are going, though not who you are. Add it only if you trust whoever runs it.'**
  String get chatLinkProxyBody;

  /// No description provided for @chatLinkProxyAdded.
  ///
  /// In en, this message translates to:
  /// **'Exit added: {name}'**
  String chatLinkProxyAdded(Object name);

  /// No description provided for @chatLinkProxyKnown.
  ///
  /// In en, this message translates to:
  /// **'That exit is already in your list'**
  String get chatLinkProxyKnown;

  /// No description provided for @linkOpenFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t open the link'**
  String get linkOpenFailed;

  /// No description provided for @p2pSelectedTitle.
  ///
  /// In en, this message translates to:
  /// **'Selected contacts'**
  String get p2pSelectedTitle;

  /// No description provided for @p2pSelectedHint.
  ///
  /// In en, this message translates to:
  /// **'Contacts allowed direct P2P under the \"Only selected\" policy. Turn one on to grant it; off follows the global policy.'**
  String get p2pSelectedHint;

  /// No description provided for @p2pSelectedEmpty.
  ///
  /// In en, this message translates to:
  /// **'No accepted contacts yet'**
  String get p2pSelectedEmpty;

  /// No description provided for @trayShow.
  ///
  /// In en, this message translates to:
  /// **'Show'**
  String get trayShow;

  /// No description provided for @trayHide.
  ///
  /// In en, this message translates to:
  /// **'Hide'**
  String get trayHide;

  /// No description provided for @trayIdentities.
  ///
  /// In en, this message translates to:
  /// **'Identities'**
  String get trayIdentities;

  /// No description provided for @trayLock.
  ///
  /// In en, this message translates to:
  /// **'Lock'**
  String get trayLock;

  /// No description provided for @trayQuit.
  ///
  /// In en, this message translates to:
  /// **'Quit'**
  String get trayQuit;

  /// No description provided for @trayUnread.
  ///
  /// In en, this message translates to:
  /// **'{count} unread'**
  String trayUnread(String count);

  /// No description provided for @chatDeleteChatTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete this chat?'**
  String get chatDeleteChatTitle;

  /// No description provided for @chatDeleteChatBody.
  ///
  /// In en, this message translates to:
  /// **'The conversation and all its messages are erased from this device. The other person is not notified.'**
  String get chatDeleteChatBody;

  /// No description provided for @chatDeleteNotifyPeer.
  ///
  /// In en, this message translates to:
  /// **'Notify the other person'**
  String get chatDeleteNotifyPeer;

  /// No description provided for @chatDeletedByPeer.
  ///
  /// In en, this message translates to:
  /// **'The other person deleted this chat on their device'**
  String get chatDeletedByPeer;

  /// No description provided for @chatDisappearingTitle.
  ///
  /// In en, this message translates to:
  /// **'Disappearing messages'**
  String get chatDisappearingTitle;

  /// No description provided for @chatDisappearingSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Messages in this chat are erased on BOTH devices once the window passes. Either of you can change it.'**
  String get chatDisappearingSubtitle;

  /// No description provided for @chatDisappearingOff.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get chatDisappearingOff;

  /// No description provided for @chatHideAfterReadTitle.
  ///
  /// In en, this message translates to:
  /// **'Hide after reading'**
  String get chatHideAfterReadTitle;

  /// No description provided for @chatHideAfterReadSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Counted from the moment each device first showed the message, so the moments differ. The message is hidden, not deleted, and a device is free not to honour it — there are no read receipts here and nothing to enforce it with.'**
  String get chatHideAfterReadSubtitle;

  /// No description provided for @chatDisappearingSetNotice.
  ///
  /// In en, this message translates to:
  /// **'Disappearing messages: {window}'**
  String chatDisappearingSetNotice(String window);

  /// No description provided for @chatHideAfterReadNotice.
  ///
  /// In en, this message translates to:
  /// **'Hide after reading: {window}'**
  String chatHideAfterReadNotice(String window);

  /// No description provided for @chatDisappearingAndHideNotice.
  ///
  /// In en, this message translates to:
  /// **'Disappearing messages: {window} · hide after reading: {readWindow}'**
  String chatDisappearingAndHideNotice(String window, String readWindow);

  /// No description provided for @chatDisappearingOffNotice.
  ///
  /// In en, this message translates to:
  /// **'Disappearing messages turned off'**
  String get chatDisappearingOffNotice;

  /// No description provided for @chatDisappearingSeconds.
  ///
  /// In en, this message translates to:
  /// **'{n} sec'**
  String chatDisappearingSeconds(int n);

  /// No description provided for @chatDisappearingMinutes.
  ///
  /// In en, this message translates to:
  /// **'{n} min'**
  String chatDisappearingMinutes(int n);

  /// No description provided for @chatDisappearingHours.
  ///
  /// In en, this message translates to:
  /// **'{n} h'**
  String chatDisappearingHours(int n);

  /// No description provided for @chatDisappearingDays.
  ///
  /// In en, this message translates to:
  /// **'{n} d'**
  String chatDisappearingDays(int n);

  /// No description provided for @chatEditTitle.
  ///
  /// In en, this message translates to:
  /// **'Edit message'**
  String get chatEditTitle;

  /// No description provided for @chatEditSave.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get chatEditSave;

  /// No description provided for @chatDeleteTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete message?'**
  String get chatDeleteTitle;

  /// No description provided for @chatDeleteForMeBody.
  ///
  /// In en, this message translates to:
  /// **'It is permanently erased here and on your other devices.'**
  String get chatDeleteForMeBody;

  /// No description provided for @chatDeleteForEveryoneBody.
  ///
  /// In en, this message translates to:
  /// **'It is erased here and a delete request is sent to the other person — but they may already have seen or copied it.'**
  String get chatDeleteForEveryoneBody;

  /// No description provided for @chatDeleteConfirm.
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get chatDeleteConfirm;

  /// No description provided for @chatDeleteIncomplete.
  ///
  /// In en, this message translates to:
  /// **'Could not confirm completion of {count} deletions. Local copies may already be removed; cleanup or synchronization may be incomplete.'**
  String chatDeleteIncomplete(int count);

  /// No description provided for @chatEditUnconfirmed.
  ///
  /// In en, this message translates to:
  /// **'Could not confirm the edit was saved and queued. Check the current message before trying again.'**
  String get chatEditUnconfirmed;

  /// No description provided for @chatEdited.
  ///
  /// In en, this message translates to:
  /// **'edited'**
  String get chatEdited;

  /// No description provided for @chatMenuRetention.
  ///
  /// In en, this message translates to:
  /// **'Auto-delete'**
  String get chatMenuRetention;

  /// No description provided for @retentionUnlimited.
  ///
  /// In en, this message translates to:
  /// **'Never'**
  String get retentionUnlimited;

  /// No description provided for @retention7.
  ///
  /// In en, this message translates to:
  /// **'After 1 week'**
  String get retention7;

  /// No description provided for @retention30.
  ///
  /// In en, this message translates to:
  /// **'After 1 month'**
  String get retention30;

  /// No description provided for @retention90.
  ///
  /// In en, this message translates to:
  /// **'After 3 months'**
  String get retention90;

  /// No description provided for @retention365.
  ///
  /// In en, this message translates to:
  /// **'After 1 year'**
  String get retention365;

  /// No description provided for @retentionCustom.
  ///
  /// In en, this message translates to:
  /// **'Custom…'**
  String get retentionCustom;

  /// No description provided for @retentionCustomN.
  ///
  /// In en, this message translates to:
  /// **'Custom ({days} days)'**
  String retentionCustomN(int days);

  /// No description provided for @retentionCustomTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete after (days)'**
  String get retentionCustomTitle;

  /// No description provided for @retentionDaysSuffix.
  ///
  /// In en, this message translates to:
  /// **'days'**
  String get retentionDaysSuffix;

  /// No description provided for @retentionApplied.
  ///
  /// In en, this message translates to:
  /// **'Older messages will be deleted'**
  String get retentionApplied;

  /// No description provided for @chatMenuRename.
  ///
  /// In en, this message translates to:
  /// **'Rename'**
  String get chatMenuRename;

  /// No description provided for @chatRenameTitle.
  ///
  /// In en, this message translates to:
  /// **'Local name'**
  String get chatRenameTitle;

  /// No description provided for @chatMenuPin.
  ///
  /// In en, this message translates to:
  /// **'Pin to top'**
  String get chatMenuPin;

  /// No description provided for @chatMenuUnpin.
  ///
  /// In en, this message translates to:
  /// **'Unpin'**
  String get chatMenuUnpin;

  /// No description provided for @chatMenuMute.
  ///
  /// In en, this message translates to:
  /// **'Mute notifications'**
  String get chatMenuMute;

  /// No description provided for @chatMenuUnmute.
  ///
  /// In en, this message translates to:
  /// **'Unmute notifications'**
  String get chatMenuUnmute;

  /// No description provided for @notificationMuteModeTitle.
  ///
  /// In en, this message translates to:
  /// **'What should still notify you?'**
  String get notificationMuteModeTitle;

  /// No description provided for @notificationMuteMentionsOnly.
  ///
  /// In en, this message translates to:
  /// **'Mentions only'**
  String get notificationMuteMentionsOnly;

  /// No description provided for @notificationMuteMentionsOnlyHint.
  ///
  /// In en, this message translates to:
  /// **'Silence new-message alerts, but notify when you are mentioned'**
  String get notificationMuteMentionsOnlyHint;

  /// No description provided for @notificationMuteNone.
  ///
  /// In en, this message translates to:
  /// **'Nothing'**
  String get notificationMuteNone;

  /// No description provided for @notificationMuteNoneHint.
  ///
  /// In en, this message translates to:
  /// **'Silence all alerts, including mentions'**
  String get notificationMuteNoneHint;

  /// No description provided for @notificationMuteCurrentMentionsOnly.
  ///
  /// In en, this message translates to:
  /// **'Mentions only until {until}'**
  String notificationMuteCurrentMentionsOnly(String until);

  /// No description provided for @notificationMuteCurrentNone.
  ///
  /// In en, this message translates to:
  /// **'Muted until {until}'**
  String notificationMuteCurrentNone(String until);

  /// No description provided for @chatMenuMarkRead.
  ///
  /// In en, this message translates to:
  /// **'Mark as read'**
  String get chatMenuMarkRead;

  /// No description provided for @chatMenuArchive.
  ///
  /// In en, this message translates to:
  /// **'Archive'**
  String get chatMenuArchive;

  /// No description provided for @chatMenuUnarchive.
  ///
  /// In en, this message translates to:
  /// **'Unarchive'**
  String get chatMenuUnarchive;

  /// No description provided for @chatsArchiveSection.
  ///
  /// In en, this message translates to:
  /// **'Archive'**
  String get chatsArchiveSection;

  /// No description provided for @chatMenuFolders.
  ///
  /// In en, this message translates to:
  /// **'Folders'**
  String get chatMenuFolders;

  /// No description provided for @chatsFolderAll.
  ///
  /// In en, this message translates to:
  /// **'All'**
  String get chatsFolderAll;

  /// No description provided for @chatsFolderNew.
  ///
  /// In en, this message translates to:
  /// **'New folder'**
  String get chatsFolderNew;

  /// No description provided for @chatsFolderName.
  ///
  /// In en, this message translates to:
  /// **'Folder name'**
  String get chatsFolderName;

  /// No description provided for @chatsFolderRename.
  ///
  /// In en, this message translates to:
  /// **'Rename folder'**
  String get chatsFolderRename;

  /// No description provided for @chatsFolderDelete.
  ///
  /// In en, this message translates to:
  /// **'Delete folder'**
  String get chatsFolderDelete;

  /// No description provided for @chatsFolderUnnamed.
  ///
  /// In en, this message translates to:
  /// **'Untitled'**
  String get chatsFolderUnnamed;

  /// No description provided for @chatsFolderEmpty.
  ///
  /// In en, this message translates to:
  /// **'No chats in this folder'**
  String get chatsFolderEmpty;

  /// No description provided for @chatsFolderNoneYet.
  ///
  /// In en, this message translates to:
  /// **'No folders yet'**
  String get chatsFolderNoneYet;

  /// No description provided for @chatMsgRequestSignature.
  ///
  /// In en, this message translates to:
  /// **'Request signature'**
  String get chatMsgRequestSignature;

  /// No description provided for @chatSignatureRequested.
  ///
  /// In en, this message translates to:
  /// **'Signature requested'**
  String get chatSignatureRequested;

  /// No description provided for @chatSignaturePending.
  ///
  /// In en, this message translates to:
  /// **'Awaiting the author\'s signature'**
  String get chatSignaturePending;

  /// No description provided for @chatSignatureVerified.
  ///
  /// In en, this message translates to:
  /// **'Authorship verified'**
  String get chatSignatureVerified;

  /// No description provided for @chatSignatureRefused.
  ///
  /// In en, this message translates to:
  /// **'The author declined to sign'**
  String get chatSignatureRefused;

  /// No description provided for @chatSignatureFailed.
  ///
  /// In en, this message translates to:
  /// **'Signature did not verify'**
  String get chatSignatureFailed;

  /// No description provided for @signatureAskTitle.
  ///
  /// In en, this message translates to:
  /// **'{who} asks you to confirm you wrote the message below'**
  String signatureAskTitle(String who);

  /// No description provided for @signatureAskConfirm.
  ///
  /// In en, this message translates to:
  /// **'Sign'**
  String get signatureAskConfirm;

  /// No description provided for @settingsSignaturePolicy.
  ///
  /// In en, this message translates to:
  /// **'Signature requests'**
  String get settingsSignaturePolicy;

  /// No description provided for @settingsSignaturePolicyHint.
  ///
  /// In en, this message translates to:
  /// **'How to answer when a contact asks you to prove you wrote a message'**
  String get settingsSignaturePolicyHint;

  /// No description provided for @screenLockTitle.
  ///
  /// In en, this message translates to:
  /// **'Locked'**
  String get screenLockTitle;

  /// No description provided for @screenLockWait.
  ///
  /// In en, this message translates to:
  /// **'Too many attempts. Try again in {seconds} s'**
  String screenLockWait(int seconds);

  /// No description provided for @settingsScreenLock.
  ///
  /// In en, this message translates to:
  /// **'Lock the screen in the background'**
  String get settingsScreenLock;

  /// No description provided for @settingsScreenLockSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not save the screen lock setting. The previous setting is still active.'**
  String get settingsScreenLockSaveFailed;

  /// No description provided for @settingsScreenLockHint.
  ///
  /// In en, this message translates to:
  /// **'Ask for the password again after the app has been away. Messages keep arriving and notifications keep working — only the screen is covered.'**
  String get settingsScreenLockHint;

  /// No description provided for @screenLockOff.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get screenLockOff;

  /// No description provided for @screenLockImmediately.
  ///
  /// In en, this message translates to:
  /// **'Immediately'**
  String get screenLockImmediately;

  /// No description provided for @screenLockOneMinute.
  ///
  /// In en, this message translates to:
  /// **'After 1 minute'**
  String get screenLockOneMinute;

  /// No description provided for @screenLockFiveMinutes.
  ///
  /// In en, this message translates to:
  /// **'After 5 minutes'**
  String get screenLockFiveMinutes;

  /// No description provided for @screenLockFifteenMinutes.
  ///
  /// In en, this message translates to:
  /// **'After 15 minutes'**
  String get screenLockFifteenMinutes;

  /// No description provided for @settingsApiTitle.
  ///
  /// In en, this message translates to:
  /// **'Automation API'**
  String get settingsApiTitle;

  /// No description provided for @settingsApiHint.
  ///
  /// In en, this message translates to:
  /// **'Off. Local REST API for bots/scripts (localhost only)'**
  String get settingsApiHint;

  /// No description provided for @settingsApiReadOnly.
  ///
  /// In en, this message translates to:
  /// **'Read-only'**
  String get settingsApiReadOnly;

  /// No description provided for @settingsApiReadOnlyHint.
  ///
  /// In en, this message translates to:
  /// **'Reads and events only — writes (send, calls) are refused'**
  String get settingsApiReadOnlyHint;

  /// No description provided for @settingsApiAddToken.
  ///
  /// In en, this message translates to:
  /// **'Add token'**
  String get settingsApiAddToken;

  /// No description provided for @settingsApiTokenName.
  ///
  /// In en, this message translates to:
  /// **'Token name (e.g. bot)'**
  String get settingsApiTokenName;

  /// No description provided for @settingsApiFileFolders.
  ///
  /// In en, this message translates to:
  /// **'Allowed folders'**
  String get settingsApiFileFolders;

  /// No description provided for @settingsApiFileFoldersHint.
  ///
  /// In en, this message translates to:
  /// **'This token can send files only from these folders. With none, sending a local file is refused.'**
  String get settingsApiFileFoldersHint;

  /// No description provided for @settingsApiFileFoldersNone.
  ///
  /// In en, this message translates to:
  /// **'No folders — local file sending is off'**
  String get settingsApiFileFoldersNone;

  /// No description provided for @settingsApiAddFolder.
  ///
  /// In en, this message translates to:
  /// **'Add a folder'**
  String get settingsApiAddFolder;

  /// No description provided for @settingsApiRevoke.
  ///
  /// In en, this message translates to:
  /// **'Revoke'**
  String get settingsApiRevoke;

  /// No description provided for @settingsApiCopyToken.
  ///
  /// In en, this message translates to:
  /// **'Copy token'**
  String get settingsApiCopyToken;

  /// No description provided for @settingsCommunication.
  ///
  /// In en, this message translates to:
  /// **'Communication'**
  String get settingsCommunication;

  /// No description provided for @settingsP2PPolicy.
  ///
  /// In en, this message translates to:
  /// **'P2P policy'**
  String get settingsP2PPolicy;

  /// No description provided for @inviteYggShare.
  ///
  /// In en, this message translates to:
  /// **'Include my Yggdrasil address'**
  String get inviteYggShare;

  /// No description provided for @inviteYggShareHint.
  ///
  /// In en, this message translates to:
  /// **'Anyone with this QR code or link can see your address and try to connect directly.'**
  String get inviteYggShareHint;

  /// No description provided for @inviteYggConnect.
  ///
  /// In en, this message translates to:
  /// **'Connect via Yggdrasil?'**
  String get inviteYggConnect;

  /// No description provided for @inviteYggConnectHint.
  ///
  /// In en, this message translates to:
  /// **'The recipient will see your Yggdrasil address. Only continue with an invitation you trust. For a pending greeting, xVeil can retry this address for up to seven days.'**
  String get inviteYggConnectHint;

  /// No description provided for @yggdrasilP2PDenied.
  ///
  /// In en, this message translates to:
  /// **'This profile blocks P2P. xVeil will not share a Yggdrasil address.'**
  String get yggdrasilP2PDenied;

  /// No description provided for @yggdrasilSystemReady.
  ///
  /// In en, this message translates to:
  /// **'xVeil can share the system Yggdrasil address with contacts allowed to use P2P. All identities on this node share that address. Reachability has not been tested.'**
  String get yggdrasilSystemReady;

  /// No description provided for @yggdrasilSystemUnavailable.
  ///
  /// In en, this message translates to:
  /// **'No system Yggdrasil address is active in xVeil. Check the system node and reopen this profile.'**
  String get yggdrasilSystemUnavailable;

  /// No description provided for @yggdrasilSystemRestart.
  ///
  /// In en, this message translates to:
  /// **'Reopen this profile to close the xVeil port on the system Yggdrasil address and end existing connections.'**
  String get yggdrasilSystemRestart;

  /// No description provided for @meshNeighbours.
  ///
  /// In en, this message translates to:
  /// **'Routing neighbours'**
  String get meshNeighbours;

  /// No description provided for @meshAutomatic.
  ///
  /// In en, this message translates to:
  /// **'Automatic'**
  String get meshAutomatic;

  /// No description provided for @meshOnly.
  ///
  /// In en, this message translates to:
  /// **'Only my neighbours'**
  String get meshOnly;

  /// No description provided for @meshMixed.
  ///
  /// In en, this message translates to:
  /// **'My neighbours first'**
  String get meshMixed;

  /// No description provided for @meshDisclosure.
  ///
  /// In en, this message translates to:
  /// **'With Mainline DHT enabled, anyone can suggest a neighbour. Its key is learned on first connection. DHT nodes and neighbours see your IP.'**
  String get meshDisclosure;

  /// No description provided for @meshPrivate.
  ///
  /// In en, this message translates to:
  /// **'Only your pinned neighbours, without public discovery. Restart xVeil after saving.'**
  String get meshPrivate;

  /// No description provided for @meshAddress.
  ///
  /// In en, this message translates to:
  /// **'Up to 8 public TCP addresses, one per line. Use IPv4:port#key with a 64-digit lowercase hexadecimal public key.'**
  String get meshAddress;

  /// No description provided for @meshInvalid.
  ///
  /// In en, this message translates to:
  /// **'Check the address, port and public key.'**
  String get meshInvalid;

  /// No description provided for @yggdrasilSystemOnly.
  ///
  /// In en, this message translates to:
  /// **'Use system Yggdrasil'**
  String get yggdrasilSystemOnly;

  /// No description provided for @yggdrasilEmbeddedHint.
  ///
  /// In en, this message translates to:
  /// **'The built-in node starts with this profile when P2P is allowed. Its routing neighbour sees your IP address. Permitted contacts see this profile’s Yggdrasil address. Restart xVeil after changing modes.'**
  String get yggdrasilEmbeddedHint;

  /// No description provided for @yggdrasilConnected.
  ///
  /// In en, this message translates to:
  /// **'Connected to a Yggdrasil neighbour. Reconnecting to a contact after their device restarts can take over a minute.'**
  String get yggdrasilConnected;

  /// No description provided for @yggdrasilWaiting.
  ///
  /// In en, this message translates to:
  /// **'xVeil automatically retries the connection to the Yggdrasil neighbour. Your mesh address stays hidden until connected.'**
  String get yggdrasilWaiting;

  /// No description provided for @yggdrasilStopped.
  ///
  /// In en, this message translates to:
  /// **'The built-in node is stopped. Check P2P permissions and reopen the profile.'**
  String get yggdrasilStopped;

  /// No description provided for @yggdrasilEmbeddedMissing.
  ///
  /// In en, this message translates to:
  /// **'The built-in node is unavailable in this build. You can explicitly select system Yggdrasil to share the system node address.'**
  String get yggdrasilEmbeddedMissing;

  /// No description provided for @inviteYggUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Check the invitation, Yggdrasil and P2P permissions for this contact.'**
  String get inviteYggUnavailable;

  /// No description provided for @yggdrasilHint.
  ///
  /// In en, this message translates to:
  /// **'Requires system Yggdrasil and P2P permission. Contacts allowed to use P2P can see the Yggdrasil node address. Different xVeil identities on the same node share this address. Restart xVeil after changing this setting.'**
  String get yggdrasilHint;

  /// No description provided for @yggdrasilError.
  ///
  /// In en, this message translates to:
  /// **'Could not read or save the Yggdrasil setting.'**
  String get yggdrasilError;

  /// No description provided for @settingsP2PPolicyNotSaved.
  ///
  /// In en, this message translates to:
  /// **'Applied for now, but it could not be saved — it will go back after a restart'**
  String get settingsP2PPolicyNotSaved;

  /// No description provided for @settingsP2PPolicyHint.
  ///
  /// In en, this message translates to:
  /// **'Allows direct transport for calls, large media, files, and device-to-device exchange when both sides consent.'**
  String get settingsP2PPolicyHint;

  /// No description provided for @settingsP2PPolicyAnonymousHint.
  ///
  /// In en, this message translates to:
  /// **'P2P is disabled while this identity uses anonymous routing.'**
  String get settingsP2PPolicyAnonymousHint;

  /// No description provided for @p2pPolicyAllowAll.
  ///
  /// In en, this message translates to:
  /// **'Allow everyone'**
  String get p2pPolicyAllowAll;

  /// No description provided for @p2pPolicyContacts.
  ///
  /// In en, this message translates to:
  /// **'Allow contacts'**
  String get p2pPolicyContacts;

  /// No description provided for @p2pPolicySelected.
  ///
  /// In en, this message translates to:
  /// **'Only selected contacts'**
  String get p2pPolicySelected;

  /// No description provided for @p2pPolicyDenied.
  ///
  /// In en, this message translates to:
  /// **'Deny'**
  String get p2pPolicyDenied;

  /// No description provided for @signaturePolicyAsk.
  ///
  /// In en, this message translates to:
  /// **'Ask each time'**
  String get signaturePolicyAsk;

  /// No description provided for @signaturePolicyAuto.
  ///
  /// In en, this message translates to:
  /// **'Sign automatically'**
  String get signaturePolicyAuto;

  /// No description provided for @signaturePolicyRefuse.
  ///
  /// In en, this message translates to:
  /// **'Always refuse'**
  String get signaturePolicyRefuse;

  /// No description provided for @settingsKeepNodeBackground.
  ///
  /// In en, this message translates to:
  /// **'Keep running in background'**
  String get settingsKeepNodeBackground;

  /// No description provided for @settingsKeepNodeBackgroundHint.
  ///
  /// In en, this message translates to:
  /// **'Receive messages with the window closed. Your session stays in memory and xVeil checks sign-in when you reopen it. Android shows a persistent notification and battery use may increase.'**
  String get settingsKeepNodeBackgroundHint;

  /// No description provided for @settingsFolderPanel.
  ///
  /// In en, this message translates to:
  /// **'Folders panel'**
  String get settingsFolderPanel;

  /// No description provided for @settingsFolderPanelHint.
  ///
  /// In en, this message translates to:
  /// **'Where chat folders are shown'**
  String get settingsFolderPanelHint;

  /// No description provided for @folderPanelLeft.
  ///
  /// In en, this message translates to:
  /// **'Left drawer'**
  String get folderPanelLeft;

  /// No description provided for @folderPanelRight.
  ///
  /// In en, this message translates to:
  /// **'Right drawer'**
  String get folderPanelRight;

  /// No description provided for @folderPanelTop.
  ///
  /// In en, this message translates to:
  /// **'Top bar'**
  String get folderPanelTop;

  /// No description provided for @mute30m.
  ///
  /// In en, this message translates to:
  /// **'30 minutes'**
  String get mute30m;

  /// No description provided for @mute1h.
  ///
  /// In en, this message translates to:
  /// **'1 hour'**
  String get mute1h;

  /// No description provided for @mute8h.
  ///
  /// In en, this message translates to:
  /// **'8 hours'**
  String get mute8h;

  /// No description provided for @mute3d.
  ///
  /// In en, this message translates to:
  /// **'3 days'**
  String get mute3d;

  /// No description provided for @mute1w.
  ///
  /// In en, this message translates to:
  /// **'1 week'**
  String get mute1w;

  /// No description provided for @mute1mo.
  ///
  /// In en, this message translates to:
  /// **'1 month'**
  String get mute1mo;

  /// No description provided for @muteForever.
  ///
  /// In en, this message translates to:
  /// **'Until I turn it back on'**
  String get muteForever;

  /// No description provided for @muteCustom.
  ///
  /// In en, this message translates to:
  /// **'Custom…'**
  String get muteCustom;

  /// No description provided for @muteCustomTitle.
  ///
  /// In en, this message translates to:
  /// **'Mute for how long?'**
  String get muteCustomTitle;

  /// No description provided for @muteHoursSuffix.
  ///
  /// In en, this message translates to:
  /// **'hours'**
  String get muteHoursSuffix;

  /// No description provided for @chatMenuCommunicationSettings.
  ///
  /// In en, this message translates to:
  /// **'Communication settings'**
  String get chatMenuCommunicationSettings;

  /// No description provided for @chatRouteTitle.
  ///
  /// In en, this message translates to:
  /// **'Chat connections'**
  String get chatRouteTitle;

  /// No description provided for @chatRouteRefresh.
  ///
  /// In en, this message translates to:
  /// **'Check again'**
  String get chatRouteRefresh;

  /// No description provided for @chatRouteOffline.
  ///
  /// In en, this message translates to:
  /// **'No default network. Local links may still work.'**
  String get chatRouteOffline;

  /// No description provided for @chatRouteInternet.
  ///
  /// In en, this message translates to:
  /// **'The system confirmed internet access.'**
  String get chatRouteInternet;

  /// No description provided for @chatRouteUnverified.
  ///
  /// In en, this message translates to:
  /// **'The system could not confirm internet access on this network.'**
  String get chatRouteUnverified;

  /// No description provided for @chatRouteAttached.
  ///
  /// In en, this message translates to:
  /// **'Network connected. Internet access unknown.'**
  String get chatRouteAttached;

  /// No description provided for @chatRouteUnknown.
  ///
  /// In en, this message translates to:
  /// **'Network status unavailable.'**
  String get chatRouteUnknown;

  /// No description provided for @chatRouteDirect.
  ///
  /// In en, this message translates to:
  /// **'Direct connection with this contact.'**
  String get chatRouteDirect;

  /// No description provided for @chatRouteFilesDenied.
  ///
  /// In en, this message translates to:
  /// **'Your P2P settings block direct file transfers in this chat.'**
  String get chatRouteFilesDenied;

  /// No description provided for @chatRouteFilesUnknown.
  ///
  /// In en, this message translates to:
  /// **'Could not check P2P permission for direct file transfers.'**
  String get chatRouteFilesUnknown;

  /// No description provided for @chatRouteYgg.
  ///
  /// In en, this message translates to:
  /// **'Direct connection over Yggdrasil.'**
  String get chatRouteYgg;

  /// No description provided for @chatRouteNoDirect.
  ///
  /// In en, this message translates to:
  /// **'No direct connection with this contact.'**
  String get chatRouteNoDirect;

  /// No description provided for @chatRoutePeersUnknown.
  ///
  /// In en, this message translates to:
  /// **'Could not check direct connections or Veil relays.'**
  String get chatRoutePeersUnknown;

  /// No description provided for @chatRouteRelay.
  ///
  /// In en, this message translates to:
  /// **'Connected to a Veil relay.'**
  String get chatRouteRelay;

  /// No description provided for @chatRouteNoRelay.
  ///
  /// In en, this message translates to:
  /// **'No Veil relay connected.'**
  String get chatRouteNoRelay;

  /// No description provided for @chatRouteRelayUnknown.
  ///
  /// In en, this message translates to:
  /// **'A connected node has not reported its relay capability.'**
  String get chatRouteRelayUnknown;

  /// No description provided for @chatRouteNostrOff.
  ///
  /// In en, this message translates to:
  /// **'Nostr fallback is off for this chat.'**
  String get chatRouteNostrOff;

  /// No description provided for @chatRouteNostrScope.
  ///
  /// In en, this message translates to:
  /// **'Nostr can carry private texts, receipts and temporary relay invitations. Calls and file transfers need a separate connection.'**
  String get chatRouteNostrScope;

  /// No description provided for @chatRouteGroupsOn.
  ///
  /// In en, this message translates to:
  /// **'You allow group and channel updates, attachment requests and availability notices over Nostr. Your contact must enable this too. Files travel separately.'**
  String get chatRouteGroupsOn;

  /// No description provided for @chatRouteGroupsOff.
  ///
  /// In en, this message translates to:
  /// **'Group and channel messages over Nostr are off for this contact.'**
  String get chatRouteGroupsOff;

  /// No description provided for @chatRouteEndpointUnknown.
  ///
  /// In en, this message translates to:
  /// **'Could not check P2P permission for address exchange over Nostr.'**
  String get chatRouteEndpointUnknown;

  /// No description provided for @chatRouteEndpointsOn.
  ///
  /// In en, this message translates to:
  /// **'You allow address exchange over Nostr. A direct connection needs P2P consent on both sides and a reachable address.'**
  String get chatRouteEndpointsOn;

  /// No description provided for @chatRouteEndpointsOff.
  ///
  /// In en, this message translates to:
  /// **'Address exchange over Nostr is off. A direct connection needs another way to find the contact’s address.'**
  String get chatRouteEndpointsOff;

  /// No description provided for @chatRouteNostrWaiting.
  ///
  /// In en, this message translates to:
  /// **'Nostr configured. No successful response in the last minute.'**
  String get chatRouteNostrWaiting;

  /// No description provided for @chatRouteNostrRejected.
  ///
  /// In en, this message translates to:
  /// **'All selected Nostr relays rejected the last publication. Check the relay settings in this chat.'**
  String get chatRouteNostrRejected;

  /// No description provided for @chatRouteNostrPreparationFailed.
  ///
  /// In en, this message translates to:
  /// **'xVeil could not prepare the latest publication for Nostr. It did not reach the relays.'**
  String get chatRouteNostrPreparationFailed;

  /// No description provided for @chatRouteNostrUnconfirmed.
  ///
  /// In en, this message translates to:
  /// **'No Nostr relay confirmed the last publication. Queued messages will retry automatically.'**
  String get chatRouteNostrUnconfirmed;

  /// No description provided for @chatRouteNostrReply.
  ///
  /// In en, this message translates to:
  /// **'A Nostr relay responded successfully in the last minute.'**
  String get chatRouteNostrReply;

  /// No description provided for @chatRouteNostrPausedDirect.
  ///
  /// In en, this message translates to:
  /// **'Nostr is paused while this contact is connected directly.'**
  String get chatRouteNostrPausedDirect;

  /// No description provided for @chatRouteNostrPausedRelay.
  ///
  /// In en, this message translates to:
  /// **'Nostr is paused because this chat uses it only when no Veil relay is connected.'**
  String get chatRouteNostrPausedRelay;

  /// No description provided for @chatRouteNostrPausedUnknown.
  ///
  /// In en, this message translates to:
  /// **'Nostr is paused until xVeil can rule out a connected Veil relay. This chat does not allow parallel use.'**
  String get chatRouteNostrPausedUnknown;

  /// No description provided for @chatRouteNostrUnknown.
  ///
  /// In en, this message translates to:
  /// **'Could not check Nostr fallback.'**
  String get chatRouteNostrUnknown;

  /// No description provided for @chatRouteNoPath.
  ///
  /// In en, this message translates to:
  /// **'xVeil retries queued texts automatically. Ask someone you trust for a temporary relay invitation.'**
  String get chatRouteNoPath;

  /// No description provided for @chatRouteReceipt.
  ///
  /// In en, this message translates to:
  /// **'Only the recipient confirms delivery. xVeil retries queued texts automatically.'**
  String get chatRouteReceipt;

  /// No description provided for @deviceRouteTitle.
  ///
  /// In en, this message translates to:
  /// **'Sync connection'**
  String get deviceRouteTitle;

  /// No description provided for @deviceRouteDirect.
  ///
  /// In en, this message translates to:
  /// **'There is a direct connection to this device.'**
  String get deviceRouteDirect;

  /// No description provided for @deviceRouteAbsent.
  ///
  /// In en, this message translates to:
  /// **'No direct connection to this device.'**
  String get deviceRouteAbsent;

  /// No description provided for @deviceRouteOff.
  ///
  /// In en, this message translates to:
  /// **'Nostr address exchange is off for this device.'**
  String get deviceRouteOff;

  /// No description provided for @deviceRouteUnverified.
  ///
  /// In en, this message translates to:
  /// **'Unable to confirm permission to exchange addresses with this device.'**
  String get deviceRouteUnverified;

  /// No description provided for @deviceRouteDenied.
  ///
  /// In en, this message translates to:
  /// **'P2P permission is required for address exchange. Check your privacy settings.'**
  String get deviceRouteDenied;

  /// No description provided for @deviceRouteMesh.
  ///
  /// In en, this message translates to:
  /// **'Yggdrasil is unavailable. Check the network and reopen the profile if you changed the node settings.'**
  String get deviceRouteMesh;

  /// No description provided for @deviceRoutePaused.
  ///
  /// In en, this message translates to:
  /// **'Address exchange via Nostr is paused while an existing connection takes priority.'**
  String get deviceRoutePaused;

  /// No description provided for @deviceRouteRejected.
  ///
  /// In en, this message translates to:
  /// **'Nostr relays rejected the last address update. Check the relays selected for this device.'**
  String get deviceRouteRejected;

  /// No description provided for @deviceRouteUnconfirmed.
  ///
  /// In en, this message translates to:
  /// **'No Nostr relay confirmed the last address update for this device.'**
  String get deviceRouteUnconfirmed;

  /// No description provided for @deviceRoutePreparationFailed.
  ///
  /// In en, this message translates to:
  /// **'xVeil could not prepare the signed address for publication via Nostr.'**
  String get deviceRoutePreparationFailed;

  /// No description provided for @deviceRouteScope.
  ///
  /// In en, this message translates to:
  /// **'For this pair, Nostr can only exchange signed addresses. File and note contents need a direct connection or a route through Veil. A connection alone does not confirm sync.'**
  String get deviceRouteScope;

  /// No description provided for @deviceRouteWaiting.
  ///
  /// In en, this message translates to:
  /// **'No connection for file and note contents is visible. Check that the other device is online.'**
  String get deviceRouteWaiting;

  /// No description provided for @nostrDeviceTitle.
  ///
  /// In en, this message translates to:
  /// **'Device addresses via Nostr'**
  String get nostrDeviceTitle;

  /// No description provided for @nostrDeviceHelp.
  ///
  /// In en, this message translates to:
  /// **'Enable P2P and Yggdrasil on both devices. Create a code on one and paste it on the other. Enter at least one shared wss:// relay. Nostr carries only encrypted, signed addresses. Files and notes travel directly.'**
  String get nostrDeviceHelp;

  /// No description provided for @nostrDevicePrivacy.
  ///
  /// In en, this message translates to:
  /// **'Share the code privately. Anyone with it can read the pair’s addresses, including IPs and ports. The relay sees your IP, event times and sizes.'**
  String get nostrDevicePrivacy;

  /// No description provided for @nostrDeviceCode.
  ///
  /// In en, this message translates to:
  /// **'Private device code'**
  String get nostrDeviceCode;

  /// No description provided for @nostrDeviceAllow.
  ///
  /// In en, this message translates to:
  /// **'Allow address exchange'**
  String get nostrDeviceAllow;

  /// No description provided for @nostrDeviceConflict.
  ///
  /// In en, this message translates to:
  /// **'A Nostr chat is configured for this device. Remove that setting in the chat first.'**
  String get nostrDeviceConflict;

  /// No description provided for @nostrChatTitle.
  ///
  /// In en, this message translates to:
  /// **'Nostr fallback'**
  String get nostrChatTitle;

  /// No description provided for @nostrChatNoCache.
  ///
  /// In en, this message translates to:
  /// **'Contact certificates have expired or could not be confirmed. Connect directly to your contact in Veil. xVeil will try to refresh the certificates automatically.'**
  String get nostrChatNoCache;

  /// No description provided for @volTitle.
  ///
  /// In en, this message translates to:
  /// **'Temporary relay'**
  String get volTitle;

  /// No description provided for @volReusable.
  ///
  /// In en, this message translates to:
  /// **'Reusable relay identity'**
  String get volReusable;

  /// No description provided for @volSingle.
  ///
  /// In en, this message translates to:
  /// **'One-time identity · new ID on every start'**
  String get volSingle;

  /// No description provided for @volReuseHelp.
  ///
  /// In en, this message translates to:
  /// **'The key stays in the encrypted profile on this device. Later starts are faster. Peers can link your sessions and IP addresses by ID. Switching this off keeps the saved key.'**
  String get volReuseHelp;

  /// No description provided for @volCreate.
  ///
  /// In en, this message translates to:
  /// **'Create and use'**
  String get volCreate;

  /// No description provided for @volRotate.
  ///
  /// In en, this message translates to:
  /// **'Replace relay identity'**
  String get volRotate;

  /// No description provided for @volRotateHelp.
  ///
  /// In en, this message translates to:
  /// **'The relay ID will change. Send a new invitation to anyone using the old one. Cancelling preparation keeps the previous key.'**
  String get volRotateHelp;

  /// No description provided for @volSaveHelp.
  ///
  /// In en, this message translates to:
  /// **'Connect external power. Creating the key can take over 15 minutes. The relay will stay off.'**
  String get volSaveHelp;

  /// No description provided for @volSaved.
  ///
  /// In en, this message translates to:
  /// **'Saved relay ID selected. The relay is off.'**
  String get volSaved;

  /// No description provided for @volModeFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not read the relay identity setting.'**
  String get volModeFailed;

  /// No description provided for @volIdle.
  ///
  /// In en, this message translates to:
  /// **'Use an invitation or help others during an outage.'**
  String get volIdle;

  /// No description provided for @volPrepare.
  ///
  /// In en, this message translates to:
  /// **'Prepare in advance'**
  String get volPrepare;

  /// No description provided for @volPrepareHelp.
  ///
  /// In en, this message translates to:
  /// **'Preparing a new identity can take over 15 minutes. Plug in to prepare while Veil is online. This opens no port. The identity stays in memory for up to one hour or until you close this profile.'**
  String get volPrepareHelp;

  /// No description provided for @volReady.
  ///
  /// In en, this message translates to:
  /// **'Identity ready for one start. The relay is off.'**
  String get volReady;

  /// No description provided for @volDiscard.
  ///
  /// In en, this message translates to:
  /// **'Discard identity'**
  String get volDiscard;

  /// No description provided for @volStarting.
  ///
  /// In en, this message translates to:
  /// **'Starting the relay…'**
  String get volStarting;

  /// No description provided for @volPreparing.
  ///
  /// In en, this message translates to:
  /// **'Creating a relay identity. If you cancel, computation may continue until setup finishes.'**
  String get volPreparing;

  /// No description provided for @volRunning.
  ///
  /// In en, this message translates to:
  /// **'Relay active. Share the invitation with both contacts.'**
  String get volRunning;

  /// No description provided for @volReturning.
  ///
  /// In en, this message translates to:
  /// **'Regular relay detected. Stopping after 30 seconds of stable service.'**
  String get volReturning;

  /// No description provided for @volStopping.
  ///
  /// In en, this message translates to:
  /// **'Stopping…'**
  String get volStopping;

  /// No description provided for @volPower.
  ///
  /// In en, this message translates to:
  /// **'Relay off. Connect external power and disable power saving.'**
  String get volPower;

  /// No description provided for @volRestored.
  ///
  /// In en, this message translates to:
  /// **'A regular relay is available.'**
  String get volRestored;

  /// No description provided for @volExpired.
  ///
  /// In en, this message translates to:
  /// **'Relay session ended.'**
  String get volExpired;

  /// No description provided for @volFailed.
  ///
  /// In en, this message translates to:
  /// **'Action failed. Check the network and retry.'**
  String get volFailed;

  /// No description provided for @volStopFailed.
  ///
  /// In en, this message translates to:
  /// **'Shutdown unconfirmed. Quit xVeil.'**
  String get volStopFailed;

  /// No description provided for @volStop.
  ///
  /// In en, this message translates to:
  /// **'Stop relay'**
  String get volStop;

  /// No description provided for @volShare.
  ///
  /// In en, this message translates to:
  /// **'Recipients need access to this address. Copying clears the entire clipboard after 45 seconds.'**
  String get volShare;

  /// No description provided for @volHandover.
  ///
  /// In en, this message translates to:
  /// **'Link relays when service returns'**
  String get volHandover;

  /// No description provided for @volHandoverHelp.
  ///
  /// In en, this message translates to:
  /// **'For this session only. The temporary relay will connect to one returning regular relay to forward messages. That relay will see your IP and relay ID.'**
  String get volHandoverHelp;

  /// No description provided for @volHost.
  ///
  /// In en, this message translates to:
  /// **'Choose a reachable IP. Peers see this IP. Requires external power. Up to 8 sessions. Average limit of 1024 kbit/s each way, excluding overhead. Short bursts may exceed it. Serves Veil DHT without mail storage or internet exit.'**
  String get volHost;

  /// No description provided for @volNoAddress.
  ///
  /// In en, this message translates to:
  /// **'No suitable address. Reopen to retry.'**
  String get volNoAddress;

  /// No description provided for @volStart.
  ///
  /// In en, this message translates to:
  /// **'Run for up to 15 minutes'**
  String get volStart;

  /// No description provided for @volTrust.
  ///
  /// In en, this message translates to:
  /// **'Only use a trusted invitation. Check the IP and ID. The relay sees your IP. Connection attempts can repeat until node restart.'**
  String get volTrust;

  /// No description provided for @volLink.
  ///
  /// In en, this message translates to:
  /// **'Relay invitation'**
  String get volLink;

  /// No description provided for @volInvalid.
  ///
  /// In en, this message translates to:
  /// **'Invalid invitation'**
  String get volInvalid;

  /// No description provided for @volBridge.
  ///
  /// In en, this message translates to:
  /// **'Link two temporary relays'**
  String get volBridge;

  /// No description provided for @volBridgeHelp.
  ///
  /// In en, this message translates to:
  /// **'If each group has its own relay, link them from one side. The other relay sees your IP and relay ID. Your relay can retry this one destination until it stops.'**
  String get volBridgeHelp;

  /// No description provided for @volBridgeRegistered.
  ///
  /// In en, this message translates to:
  /// **'Your relay registered the invitation. Check delivery to the other group.'**
  String get volBridgeRegistered;

  /// No description provided for @volJoin.
  ///
  /// In en, this message translates to:
  /// **'Connect to this relay'**
  String get volJoin;

  /// No description provided for @volFind.
  ///
  /// In en, this message translates to:
  /// **'Find this contact’s relay'**
  String get volFind;

  /// No description provided for @volSend.
  ///
  /// In en, this message translates to:
  /// **'Send my relay address to this contact'**
  String get volSend;

  /// No description provided for @volDisclosure.
  ///
  /// In en, this message translates to:
  /// **'This contact will see your IP and relay ID. The invitation expires when the lease ends (up to 15 minutes). Nostr relays may retain the encrypted copy longer.'**
  String get volDisclosure;

  /// No description provided for @volSent.
  ///
  /// In en, this message translates to:
  /// **'Nostr accepted the encrypted invitation. Ask your contact to search here.'**
  String get volSent;

  /// No description provided for @volNone.
  ///
  /// In en, this message translates to:
  /// **'No valid invitation found. Check your Nostr settings or try again.'**
  String get volNone;

  /// No description provided for @volCheck.
  ///
  /// In en, this message translates to:
  /// **'Check the IP and ID before connecting. The relay will see your IP. Your node may retry until restarted.'**
  String get volCheck;

  /// No description provided for @volUnreachable.
  ///
  /// In en, this message translates to:
  /// **'Share a direct invitation from temporary relay settings and wait for a different identity to connect.'**
  String get volUnreachable;

  /// No description provided for @volConnected.
  ///
  /// In en, this message translates to:
  /// **'Connected to the verified temporary relay.'**
  String get volConnected;

  /// No description provided for @volPending.
  ///
  /// In en, this message translates to:
  /// **'Connection unconfirmed. The node may retry until restarted.'**
  String get volPending;

  /// No description provided for @nostrChatHelp.
  ///
  /// In en, this message translates to:
  /// **'While Veil is available, create a code and share it with your contact in a secure chat. Save the same code and at least one common relay on both devices. Valid contact certificates are required.'**
  String get nostrChatHelp;

  /// No description provided for @nostrChatGroups.
  ///
  /// In en, this message translates to:
  /// **'Groups and communities over Nostr'**
  String get nostrChatGroups;

  /// No description provided for @nostrChatGroupsHelp.
  ///
  /// In en, this message translates to:
  /// **'Enable on both sides. Relays carry encrypted group and channel updates, attachment requests and availability notices. Between your linked devices they also carry encrypted cloud metadata. Relays see sizes and timing. Files travel separately. xVeil can keep an extra connection to each relay open for up to 30 seconds to receive replies.'**
  String get nostrChatGroupsHelp;

  /// No description provided for @nostrChatEndpoints.
  ///
  /// In en, this message translates to:
  /// **'Arrange P2P over Nostr'**
  String get nostrChatEndpoints;

  /// No description provided for @nostrChatEndpointsHelp.
  ///
  /// In en, this message translates to:
  /// **'Allow P2P and enable this setting on both sides. Your contact can learn your IP addresses and ports. The relay receives a sealed offer. A reachable address is required. When address exchange is allowed, xVeil may stay connected to each selected relay between polls to receive address requests.'**
  String get nostrChatEndpointsHelp;

  /// No description provided for @nostrChatAlongside.
  ///
  /// In en, this message translates to:
  /// **'Use Nostr even when Veil relays are available'**
  String get nostrChatAlongside;

  /// No description provided for @nostrChatAlongsideHelp.
  ///
  /// In en, this message translates to:
  /// **'Enable on both sides if Veil relays are reachable but messages do not arrive. Until you have a direct connection to your contact, xVeil will also send and receive messages via Nostr.'**
  String get nostrChatAlongsideHelp;

  /// No description provided for @nostrChatPrivacy.
  ///
  /// In en, this message translates to:
  /// **'When using Nostr, the selected relays see your IP address, timing, size and chat label. They may retain encrypted data. The code includes both participants’ IDs.'**
  String get nostrChatPrivacy;

  /// No description provided for @nostrChatCode.
  ///
  /// In en, this message translates to:
  /// **'Chat code'**
  String get nostrChatCode;

  /// No description provided for @nostrChatCreate.
  ///
  /// In en, this message translates to:
  /// **'Create code'**
  String get nostrChatCreate;

  /// No description provided for @nostrChatRelays.
  ///
  /// In en, this message translates to:
  /// **'Up to four wss:// addresses, one per line'**
  String get nostrChatRelays;

  /// No description provided for @nostrChatError.
  ///
  /// In en, this message translates to:
  /// **'Could not save this setting. Check the code, relay addresses and available settings space.'**
  String get nostrChatError;

  /// No description provided for @chatMenuP2P.
  ///
  /// In en, this message translates to:
  /// **'P2P connection'**
  String get chatMenuP2P;

  /// No description provided for @contactP2PFollowGlobal.
  ///
  /// In en, this message translates to:
  /// **'Follow global policy'**
  String get contactP2PFollowGlobal;

  /// No description provided for @contactP2PAllow.
  ///
  /// In en, this message translates to:
  /// **'Allow'**
  String get contactP2PAllow;

  /// No description provided for @contactP2PDeny.
  ///
  /// In en, this message translates to:
  /// **'Deny'**
  String get contactP2PDeny;

  /// No description provided for @contactP2PHint.
  ///
  /// In en, this message translates to:
  /// **'Allow lets messages and calls with this contact take a direct route: much faster, and it shows them your IP address. Anything else keeps the conversation on the relay path. Messages are delivered either way.'**
  String get contactP2PHint;

  /// No description provided for @chatMenuAllowPeerDelete.
  ///
  /// In en, this message translates to:
  /// **'Let this contact delete at me'**
  String get chatMenuAllowPeerDelete;

  /// No description provided for @chatMenuAllowPeerDeleteHint.
  ///
  /// In en, this message translates to:
  /// **'When on, their unsend removes your copy of that message too. Clearing a whole chat is a separate setting.'**
  String get chatMenuAllowPeerDeleteHint;

  /// No description provided for @chatMenuUnblock.
  ///
  /// In en, this message translates to:
  /// **'Unblock'**
  String get chatMenuUnblock;

  /// No description provided for @chatMenuClearHistory.
  ///
  /// In en, this message translates to:
  /// **'Clear history'**
  String get chatMenuClearHistory;

  /// No description provided for @chatMenuDeleteConversation.
  ///
  /// In en, this message translates to:
  /// **'Delete conversation'**
  String get chatMenuDeleteConversation;

  /// No description provided for @chatClearHistoryTitle.
  ///
  /// In en, this message translates to:
  /// **'Clear history?'**
  String get chatClearHistoryTitle;

  /// No description provided for @chatClearHistoryBody.
  ///
  /// In en, this message translates to:
  /// **'Every message in this chat is erased here and on your other devices, and the other person is asked to erase their copy too. The contact stays, so you can keep messaging.'**
  String get chatClearHistoryBody;

  /// No description provided for @chatClearHistoryConfirm.
  ///
  /// In en, this message translates to:
  /// **'Clear'**
  String get chatClearHistoryConfirm;

  /// No description provided for @chatMsgInfo.
  ///
  /// In en, this message translates to:
  /// **'Message info'**
  String get chatMsgInfo;

  /// No description provided for @chatMsgHistory.
  ///
  /// In en, this message translates to:
  /// **'Edit history'**
  String get chatMsgHistory;

  /// No description provided for @chatHistoryEmpty.
  ///
  /// In en, this message translates to:
  /// **'No earlier versions'**
  String get chatHistoryEmpty;

  /// No description provided for @chatHistoryOriginal.
  ///
  /// In en, this message translates to:
  /// **'Original'**
  String get chatHistoryOriginal;

  /// No description provided for @chatHistoryEdited.
  ///
  /// In en, this message translates to:
  /// **'Edited'**
  String get chatHistoryEdited;

  /// No description provided for @msgInfoId.
  ///
  /// In en, this message translates to:
  /// **'ID'**
  String get msgInfoId;

  /// No description provided for @msgInfoTime.
  ///
  /// In en, this message translates to:
  /// **'Time'**
  String get msgInfoTime;

  /// No description provided for @msgInfoClaimedSentAt.
  ///
  /// In en, this message translates to:
  /// **'Sender’s clock (unverified)'**
  String get msgInfoClaimedSentAt;

  /// No description provided for @msgInfoReceivedAt.
  ///
  /// In en, this message translates to:
  /// **'Received on this device'**
  String get msgInfoReceivedAt;

  /// No description provided for @msgInfoDirection.
  ///
  /// In en, this message translates to:
  /// **'Direction'**
  String get msgInfoDirection;

  /// No description provided for @msgInfoStatus.
  ///
  /// In en, this message translates to:
  /// **'Status'**
  String get msgInfoStatus;

  /// No description provided for @msgInfoFile.
  ///
  /// In en, this message translates to:
  /// **'File'**
  String get msgInfoFile;

  /// No description provided for @msgInfoSize.
  ///
  /// In en, this message translates to:
  /// **'Size'**
  String get msgInfoSize;

  /// No description provided for @msgInfoAuthor.
  ///
  /// In en, this message translates to:
  /// **'Author'**
  String get msgInfoAuthor;

  /// No description provided for @msgInfoSeq.
  ///
  /// In en, this message translates to:
  /// **'Sequence'**
  String get msgInfoSeq;

  /// No description provided for @msgInfoEdited.
  ///
  /// In en, this message translates to:
  /// **'Edited'**
  String get msgInfoEdited;

  /// No description provided for @msgInfoYes.
  ///
  /// In en, this message translates to:
  /// **'Yes'**
  String get msgInfoYes;

  /// No description provided for @chatMsgCopyMeta.
  ///
  /// In en, this message translates to:
  /// **'Copy with metadata'**
  String get chatMsgCopyMeta;

  /// No description provided for @chatMsgReply.
  ///
  /// In en, this message translates to:
  /// **'Reply'**
  String get chatMsgReply;

  /// No description provided for @chatMsgForward.
  ///
  /// In en, this message translates to:
  /// **'Forward'**
  String get chatMsgForward;

  /// No description provided for @chatMsgSelect.
  ///
  /// In en, this message translates to:
  /// **'Select'**
  String get chatMsgSelect;

  /// No description provided for @chatMsgDelete.
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get chatMsgDelete;

  /// No description provided for @chatMsgDeleteTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete messages?'**
  String get chatMsgDeleteTitle;

  /// No description provided for @chatReplyingTo.
  ///
  /// In en, this message translates to:
  /// **'Replying to'**
  String get chatReplyingTo;

  /// No description provided for @chatQuoteUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Quoted message'**
  String get chatQuoteUnavailable;

  /// No description provided for @chatFileLabel.
  ///
  /// In en, this message translates to:
  /// **'File'**
  String get chatFileLabel;

  /// No description provided for @chatForwarded.
  ///
  /// In en, this message translates to:
  /// **'Forwarded'**
  String get chatForwarded;

  /// No description provided for @chatForwardResult.
  ///
  /// In en, this message translates to:
  /// **'Saved {retained} of {total} in the destination chat. Network submission unconfirmed: {unconfirmed}.'**
  String chatForwardResult(int retained, int total, int unconfirmed);

  /// No description provided for @chatForwardPrepareFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not prepare forwarding. Nothing was forwarded.'**
  String get chatForwardPrepareFailed;

  /// No description provided for @chatYou.
  ///
  /// In en, this message translates to:
  /// **'you'**
  String get chatYou;

  /// No description provided for @chatForwardedFrom.
  ///
  /// In en, this message translates to:
  /// **'Forwarded from {name}'**
  String chatForwardedFrom(String name);

  /// No description provided for @chatForwardTo.
  ///
  /// In en, this message translates to:
  /// **'Forward to'**
  String get chatForwardTo;

  /// No description provided for @chatMsgDeleteSelectedBody.
  ///
  /// In en, this message translates to:
  /// **'Delete {count} selected message(s)?'**
  String chatMsgDeleteSelectedBody(int count);

  /// No description provided for @dirIncoming.
  ///
  /// In en, this message translates to:
  /// **'Received'**
  String get dirIncoming;

  /// No description provided for @dirOutgoing.
  ///
  /// In en, this message translates to:
  /// **'Sent'**
  String get dirOutgoing;

  /// No description provided for @msgStatusSending.
  ///
  /// In en, this message translates to:
  /// **'Sending…'**
  String get msgStatusSending;

  /// No description provided for @msgStatusSent.
  ///
  /// In en, this message translates to:
  /// **'Sent'**
  String get msgStatusSent;

  /// No description provided for @msgStatusDelivered.
  ///
  /// In en, this message translates to:
  /// **'Delivered'**
  String get msgStatusDelivered;

  /// No description provided for @msgStatusFailed.
  ///
  /// In en, this message translates to:
  /// **'Failed'**
  String get msgStatusFailed;

  /// No description provided for @identityPickerTitle.
  ///
  /// In en, this message translates to:
  /// **'Choose an identity'**
  String get identityPickerTitle;

  /// No description provided for @identityPickerSubtitle.
  ///
  /// In en, this message translates to:
  /// **'This vault holds several identities — pick one to act as.'**
  String get identityPickerSubtitle;

  /// No description provided for @networkTitle.
  ///
  /// In en, this message translates to:
  /// **'Overlay network'**
  String get networkTitle;

  /// No description provided for @networkMeteredEconomyTitle.
  ///
  /// In en, this message translates to:
  /// **'Save data on metered networks'**
  String get networkMeteredEconomyTitle;

  /// No description provided for @networkMeteredEconomyDescription.
  ///
  /// In en, this message translates to:
  /// **'Stops extra background discovery when three relays can receive for you. Turn off to use the normal discovery target.'**
  String get networkMeteredEconomyDescription;

  /// No description provided for @reachOffline.
  ///
  /// In en, this message translates to:
  /// **'No connection to other Veil nodes'**
  String get reachOffline;

  /// No description provided for @reachCannotBeReached.
  ///
  /// In en, this message translates to:
  /// **'Connected · Invitations may be delayed'**
  String get reachCannotBeReached;

  /// No description provided for @localIpcFailureTitle.
  ///
  /// In en, this message translates to:
  /// **'Connection to the local node interrupted'**
  String get localIpcFailureTitle;

  /// No description provided for @localIpcFailureDetail.
  ///
  /// In en, this message translates to:
  /// **'Network peers may still be connected, but the app cannot use one or more local channels.'**
  String get localIpcFailureDetail;

  /// No description provided for @localIpcRecover.
  ///
  /// In en, this message translates to:
  /// **'Reconnect local node'**
  String get localIpcRecover;

  /// No description provided for @localIpcRecoverConfirm.
  ///
  /// In en, this message translates to:
  /// **'Restarting the local node may interrupt active calls and transfers. Stored messages and files are kept.'**
  String get localIpcRecoverConfirm;

  /// No description provided for @localIpcRecoveryFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not reconnect the local node. Try again later.'**
  String get localIpcRecoveryFailed;

  /// No description provided for @localIpcChat.
  ///
  /// In en, this message translates to:
  /// **'Chats'**
  String get localIpcChat;

  /// No description provided for @localIpcCalls.
  ///
  /// In en, this message translates to:
  /// **'Call signaling'**
  String get localIpcCalls;

  /// No description provided for @localIpcMailbox.
  ///
  /// In en, this message translates to:
  /// **'Offline mailbox'**
  String get localIpcMailbox;

  /// No description provided for @localIpcCloud.
  ///
  /// In en, this message translates to:
  /// **'Cloud access'**
  String get localIpcCloud;

  /// No description provided for @localIpcMedia.
  ///
  /// In en, this message translates to:
  /// **'Call media'**
  String get localIpcMedia;

  /// No description provided for @localIpcSibling.
  ///
  /// In en, this message translates to:
  /// **'Device synchronization'**
  String get localIpcSibling;

  /// No description provided for @localIpcIdle.
  ///
  /// In en, this message translates to:
  /// **'inactivity timeout'**
  String get localIpcIdle;

  /// No description provided for @localIpcCapacity.
  ///
  /// In en, this message translates to:
  /// **'direct stream limit reached; using alternative transfer'**
  String get localIpcCapacity;

  /// No description provided for @localIpcFiles.
  ///
  /// In en, this message translates to:
  /// **'File transfers'**
  String get localIpcFiles;

  /// No description provided for @localIpcEof.
  ///
  /// In en, this message translates to:
  /// **'local channel closed'**
  String get localIpcEof;

  /// No description provided for @localIpcIo.
  ///
  /// In en, this message translates to:
  /// **'local I/O error'**
  String get localIpcIo;

  /// No description provided for @localIpcProtocol.
  ///
  /// In en, this message translates to:
  /// **'local protocol error'**
  String get localIpcProtocol;

  /// No description provided for @localIpcWriter.
  ///
  /// In en, this message translates to:
  /// **'local sender stopped'**
  String get localIpcWriter;

  /// No description provided for @localIpcQueue.
  ///
  /// In en, this message translates to:
  /// **'local queue refused reliable data'**
  String get localIpcQueue;

  /// No description provided for @reachNodeDown.
  ///
  /// In en, this message translates to:
  /// **'The node is not running — tap to see why'**
  String get reachNodeDown;

  /// No description provided for @reachNoRoute.
  ///
  /// In en, this message translates to:
  /// **'No way into the network — tap to choose one'**
  String get reachNoRoute;

  /// No description provided for @networkStatusConnected.
  ///
  /// In en, this message translates to:
  /// **'Connected'**
  String get networkStatusConnected;

  /// No description provided for @networkStatusConnecting.
  ///
  /// In en, this message translates to:
  /// **'Connecting…'**
  String get networkStatusConnecting;

  /// No description provided for @networkStatusOffline.
  ///
  /// In en, this message translates to:
  /// **'Offline'**
  String get networkStatusOffline;

  /// No description provided for @networkPeers.
  ///
  /// In en, this message translates to:
  /// **'{count} peers'**
  String networkPeers(int count);

  /// No description provided for @settingsTitle.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get settingsTitle;

  /// No description provided for @settingsStorage.
  ///
  /// In en, this message translates to:
  /// **'Storage & spaces'**
  String get settingsStorage;

  /// No description provided for @settingsStorageCompact.
  ///
  /// In en, this message translates to:
  /// **'Compact storage'**
  String get settingsStorageCompact;

  /// No description provided for @settingsStorageCompactBody.
  ///
  /// In en, this message translates to:
  /// **'Reclaim unused space — the app reopens. Compaction keeps only the identities whose passwords you give it, so the next step asks you to name every one in this container. Anything left unnamed is dropped.'**
  String get settingsStorageCompactBody;

  /// No description provided for @settingsStorageReclaimable.
  ///
  /// In en, this message translates to:
  /// **'{size} of it can be reclaimed by compacting'**
  String settingsStorageReclaimable(String size);

  /// No description provided for @settingsStorageBloatTitle.
  ///
  /// In en, this message translates to:
  /// **'Compacting would free about {size}'**
  String settingsStorageBloatTitle(String size);

  /// No description provided for @settingsStorageBloatBody.
  ///
  /// In en, this message translates to:
  /// **'Most of this file is padding left over from earlier writes — normal for this storage, but it never shrinks on its own. Compact it when convenient.'**
  String get settingsStorageBloatBody;

  /// No description provided for @settingsStorageCompactDone.
  ///
  /// In en, this message translates to:
  /// **'Reclaimed'**
  String get settingsStorageCompactDone;

  /// No description provided for @settingsStorageCompactFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t compact storage'**
  String get settingsStorageCompactFailed;

  /// No description provided for @settingsStorageCompactRepairIncomplete.
  ///
  /// In en, this message translates to:
  /// **'Storage was not compacted because checking identities and updating their list did not finish. The original storage is unchanged. Try again.'**
  String get settingsStorageCompactRepairIncomplete;

  /// No description provided for @settingsStorageAutoCompact.
  ///
  /// In en, this message translates to:
  /// **'Auto-compact on unlock'**
  String get settingsStorageAutoCompact;

  /// No description provided for @settingsStorageAutoCompactBody.
  ///
  /// In en, this message translates to:
  /// **'Compact automatically when the container bloats. Keeps only the identity you unlock with, so turn it on only while this is the only identity here — if another one is ever added, this turns itself off.'**
  String get settingsStorageAutoCompactBody;

  /// No description provided for @settingsStorageAutoCompactConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Only this identity lives here?'**
  String get settingsStorageAutoCompactConfirmTitle;

  /// No description provided for @settingsStorageAutoCompactConfirmBody.
  ///
  /// In en, this message translates to:
  /// **'Automatic compaction rewrites the container keeping only the identity you unlocked with. Anything else it holds — a second identity, a decoy master, a space opened by a different password — is deleted by that rewrite, without asking and with no way back.\n\nThis app cannot check: a deniable container is built so that it cannot see what it has not been given the password to. Only you know.'**
  String get settingsStorageAutoCompactConfirmBody;

  /// No description provided for @settingsStorageAutoCompactConfirmAction.
  ///
  /// In en, this message translates to:
  /// **'It is the only one — turn on'**
  String get settingsStorageAutoCompactConfirmAction;

  /// No description provided for @settingsCompactOffer.
  ///
  /// In en, this message translates to:
  /// **'Offer to compact'**
  String get settingsCompactOffer;

  /// No description provided for @settingsCompactOfferHint.
  ///
  /// In en, this message translates to:
  /// **'Notice when a lot of the container is dead padding and offer to reclaim it. The offer asks for every identity’s password first, so nothing hidden is lost.'**
  String get settingsCompactOfferHint;

  /// No description provided for @settingsCompactOfferPeriod.
  ///
  /// In en, this message translates to:
  /// **'Ask no more often than'**
  String get settingsCompactOfferPeriod;

  /// No description provided for @settingsCompactOfferThreshold.
  ///
  /// In en, this message translates to:
  /// **'Only when this much would come back'**
  String get settingsCompactOfferThreshold;

  /// No description provided for @compactOfferTitle.
  ///
  /// In en, this message translates to:
  /// **'Reclaim storage space?'**
  String get compactOfferTitle;

  /// No description provided for @compactOfferBody.
  ///
  /// In en, this message translates to:
  /// **'This container is {now}, and about {after} of it is live data. Compacting rewrites it without the dead padding.'**
  String compactOfferBody(String now, String after);

  /// No description provided for @compactOfferApprox.
  ///
  /// In en, this message translates to:
  /// **'At least this much — other identities in this container are counted as dead until you unlock them below.'**
  String get compactOfferApprox;

  /// No description provided for @compactOfferPasswordsHint.
  ///
  /// In en, this message translates to:
  /// **'Enter the password of EVERY identity in this container. Anything left unlocked here is deleted by the compaction.'**
  String get compactOfferPasswordsHint;

  /// No description provided for @compactOfferPassword.
  ///
  /// In en, this message translates to:
  /// **'Identity password'**
  String get compactOfferPassword;

  /// No description provided for @compactOfferAdd.
  ///
  /// In en, this message translates to:
  /// **'Unlock and keep'**
  String get compactOfferAdd;

  /// No description provided for @compactOfferUnknown.
  ///
  /// In en, this message translates to:
  /// **'That password does not open anything here'**
  String get compactOfferUnknown;

  /// No description provided for @compactOfferAlready.
  ///
  /// In en, this message translates to:
  /// **'Already on the list'**
  String get compactOfferAlready;

  /// No description provided for @compactOfferKeeping.
  ///
  /// In en, this message translates to:
  /// **'Will be kept'**
  String get compactOfferKeeping;

  /// No description provided for @compactOfferMasterOnly.
  ///
  /// In en, this message translates to:
  /// **'This password keeps this space only. The {count, plural, =1{identity} other{{count} identities}} under it have their own passwords — enter each, or they are deleted.'**
  String compactOfferMasterOnly(int count);

  /// No description provided for @compactOfferStillNeeded.
  ///
  /// In en, this message translates to:
  /// **'Still to unlock, or they are deleted:'**
  String get compactOfferStillNeeded;

  /// No description provided for @compactOfferRun.
  ///
  /// In en, this message translates to:
  /// **'Compact now'**
  String get compactOfferRun;

  /// No description provided for @settingsCompactOfferDays.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 day} other{{count} days}}'**
  String settingsCompactOfferDays(int count);

  /// No description provided for @settingsStorageLeanPadding.
  ///
  /// In en, this message translates to:
  /// **'Save storage space'**
  String get settingsStorageLeanPadding;

  /// No description provided for @settingsStorageLeanPaddingBody.
  ///
  /// In en, this message translates to:
  /// **'Enabled by default: future writes use less padding, so the container grows much less. Turn off for stronger size-change masking. Applies after the app reopens.'**
  String get settingsStorageLeanPaddingBody;

  /// No description provided for @settingsStoragePasswordHint.
  ///
  /// In en, this message translates to:
  /// **'Your password'**
  String get settingsStoragePasswordHint;

  /// No description provided for @settingsAppearance.
  ///
  /// In en, this message translates to:
  /// **'Appearance'**
  String get settingsAppearance;

  /// No description provided for @settingsAbout.
  ///
  /// In en, this message translates to:
  /// **'About'**
  String get settingsAbout;

  /// No description provided for @chatSenderIdentity.
  ///
  /// In en, this message translates to:
  /// **'Sending as · {name}'**
  String chatSenderIdentity(String name);

  /// No description provided for @settingsConnectionTitle.
  ///
  /// In en, this message translates to:
  /// **'Connection'**
  String get settingsConnectionTitle;

  /// No description provided for @settingsConnectionHint.
  ///
  /// In en, this message translates to:
  /// **'Network status, peer discovery and routing'**
  String get settingsConnectionHint;

  /// No description provided for @settingsLocalSection.
  ///
  /// In en, this message translates to:
  /// **'On this device'**
  String get settingsLocalSection;

  /// No description provided for @settingsIdentitySection.
  ///
  /// In en, this message translates to:
  /// **'Selected identity'**
  String get settingsIdentitySection;

  /// No description provided for @settingsPeerPrivacy.
  ///
  /// In en, this message translates to:
  /// **'Direct connections and signatures'**
  String get settingsPeerPrivacy;

  /// No description provided for @settingsStorageTuning.
  ///
  /// In en, this message translates to:
  /// **'Cleanup reminders and container padding'**
  String get settingsStorageTuning;

  /// No description provided for @settingsAdvanced.
  ///
  /// In en, this message translates to:
  /// **'Advanced'**
  String get settingsAdvanced;

  /// No description provided for @settingsAdvancedHint.
  ///
  /// In en, this message translates to:
  /// **'Nodes, routing and diagnostics'**
  String get settingsAdvancedHint;

  /// No description provided for @updateSectionTitle.
  ///
  /// In en, this message translates to:
  /// **'Updates'**
  String get updateSectionTitle;

  /// No description provided for @desktopChannel.
  ///
  /// In en, this message translates to:
  /// **'Desktop updates'**
  String get desktopChannel;

  /// No description provided for @desktopLauncher.
  ///
  /// In en, this message translates to:
  /// **'Open xVeil via xveil-start to enable automatic updates.'**
  String get desktopLauncher;

  /// No description provided for @desktopTrust.
  ///
  /// In en, this message translates to:
  /// **'GitHub sees your IP. Only releases signed by the developer can be installed. Restart with the Update button.'**
  String get desktopTrust;

  /// No description provided for @desktopDht.
  ///
  /// In en, this message translates to:
  /// **'Download verified archives from peers via public DHT (reveals your IP)'**
  String get desktopDht;

  /// No description provided for @desktopAuto.
  ///
  /// In en, this message translates to:
  /// **'Automatically download updates from GitHub'**
  String get desktopAuto;

  /// No description provided for @desktopRestart.
  ///
  /// In en, this message translates to:
  /// **'Update'**
  String get desktopRestart;

  /// No description provided for @desktopBusy.
  ///
  /// In en, this message translates to:
  /// **'Finish calls and file transfers before restarting.'**
  String get desktopBusy;

  /// No description provided for @desktopPaused.
  ///
  /// In en, this message translates to:
  /// **'Updates paused in anonymous mode'**
  String get desktopPaused;

  /// No description provided for @updateCheckSwitch.
  ///
  /// In en, this message translates to:
  /// **'Check for updates'**
  String get updateCheckSwitch;

  /// No description provided for @updateCheckHint.
  ///
  /// In en, this message translates to:
  /// **'Asks github.com once a day whether a newer xVeil exists. The request tells GitHub that this device runs xVeil, and from what address.'**
  String get updateCheckHint;

  /// No description provided for @updateCheckChoiceNotSaved.
  ///
  /// In en, this message translates to:
  /// **'This choice could not be saved and will be back after a restart.'**
  String get updateCheckChoiceNotSaved;

  /// No description provided for @updateCheckNow.
  ///
  /// In en, this message translates to:
  /// **'Check now'**
  String get updateCheckNow;

  /// No description provided for @updateChecking.
  ///
  /// In en, this message translates to:
  /// **'Checking…'**
  String get updateChecking;

  /// No description provided for @updateUpToDate.
  ///
  /// In en, this message translates to:
  /// **'You have the latest release'**
  String get updateUpToDate;

  /// No description provided for @updateCouldNotCheck.
  ///
  /// In en, this message translates to:
  /// **'Could not check for updates'**
  String get updateCouldNotCheck;

  /// No description provided for @updateAvailable.
  ///
  /// In en, this message translates to:
  /// **'Version {version} is available'**
  String updateAvailable(Object version);

  /// No description provided for @updateOpenRelease.
  ///
  /// In en, this message translates to:
  /// **'Open the release page'**
  String get updateOpenRelease;

  /// No description provided for @updateNotChecked.
  ///
  /// In en, this message translates to:
  /// **'Not checked yet'**
  String get updateNotChecked;

  /// No description provided for @settingsLanguage.
  ///
  /// In en, this message translates to:
  /// **'Language'**
  String get settingsLanguage;

  /// No description provided for @settingsLockNow.
  ///
  /// In en, this message translates to:
  /// **'Lock now'**
  String get settingsLockNow;

  /// No description provided for @settingsSwitchIdentity.
  ///
  /// In en, this message translates to:
  /// **'Switch identity'**
  String get settingsSwitchIdentity;

  /// No description provided for @identitySelectionUnreadable.
  ///
  /// In en, this message translates to:
  /// **'Could not read the selected identity’s profile. Try again.'**
  String get identitySelectionUnreadable;

  /// No description provided for @identitySelectionDamaged.
  ///
  /// In en, this message translates to:
  /// **'The selected identity’s profile is damaged.'**
  String get identitySelectionDamaged;

  /// No description provided for @settingsAddIdentity.
  ///
  /// In en, this message translates to:
  /// **'Add identity'**
  String get settingsAddIdentity;

  /// No description provided for @settingsFiles.
  ///
  /// In en, this message translates to:
  /// **'Files'**
  String get settingsFiles;

  /// No description provided for @settingsFilesHint.
  ///
  /// In en, this message translates to:
  /// **'Auto-download limit & blocked types'**
  String get settingsFilesHint;

  /// No description provided for @fileSettingsTitle.
  ///
  /// In en, this message translates to:
  /// **'File downloads'**
  String get fileSettingsTitle;

  /// No description provided for @fileAutoLimit.
  ///
  /// In en, this message translates to:
  /// **'Auto-download up to'**
  String get fileAutoLimit;

  /// No description provided for @fileAutoLimitHint.
  ///
  /// In en, this message translates to:
  /// **'Bigger files are offered — you choose whether to download.'**
  String get fileAutoLimitHint;

  /// No description provided for @fileAlwaysAsk.
  ///
  /// In en, this message translates to:
  /// **'Always ask'**
  String get fileAlwaysAsk;

  /// No description provided for @fileBlockedTitle.
  ///
  /// In en, this message translates to:
  /// **'Never auto-download these types'**
  String get fileBlockedTitle;

  /// No description provided for @fileBlockedHint.
  ///
  /// In en, this message translates to:
  /// **'These always wait for your tap (e.g. apk, exe), even when small.'**
  String get fileBlockedHint;

  /// No description provided for @fileAddType.
  ///
  /// In en, this message translates to:
  /// **'Add type'**
  String get fileAddType;

  /// No description provided for @fileTypeHint.
  ///
  /// In en, this message translates to:
  /// **'Extension, e.g. apk'**
  String get fileTypeHint;

  /// No description provided for @fileDownloadTitle.
  ///
  /// In en, this message translates to:
  /// **'Download file'**
  String get fileDownloadTitle;

  /// No description provided for @fileSaveEncrypted.
  ///
  /// In en, this message translates to:
  /// **'Encrypted storage'**
  String get fileSaveEncrypted;

  /// No description provided for @fileSaveEncryptedHint.
  ///
  /// In en, this message translates to:
  /// **'Kept in the app, encrypted on disk'**
  String get fileSaveEncryptedHint;

  /// No description provided for @fileSavePlain.
  ///
  /// In en, this message translates to:
  /// **'Save to disk (unencrypted)'**
  String get fileSavePlain;

  /// No description provided for @fileSavePlainHint.
  ///
  /// In en, this message translates to:
  /// **'A plain file you choose — not protected'**
  String get fileSavePlainHint;

  /// No description provided for @fileSavePlainWarn.
  ///
  /// In en, this message translates to:
  /// **'This file will be saved UNENCRYPTED on disk. Anyone with access to the device can read it. Continue?'**
  String get fileSavePlainWarn;

  /// No description provided for @fileSavePlainConfirm.
  ///
  /// In en, this message translates to:
  /// **'Save unencrypted'**
  String get fileSavePlainConfirm;

  /// No description provided for @fileLargeMode.
  ///
  /// In en, this message translates to:
  /// **'Large files'**
  String get fileLargeMode;

  /// No description provided for @fileLargeModeHint.
  ///
  /// In en, this message translates to:
  /// **'When you download a file too big for the hidden volume'**
  String get fileLargeModeHint;

  /// No description provided for @fileLargeModeAsk.
  ///
  /// In en, this message translates to:
  /// **'Ask each time'**
  String get fileLargeModeAsk;

  /// No description provided for @fileCustomSize.
  ///
  /// In en, this message translates to:
  /// **'Custom…'**
  String get fileCustomSize;

  /// No description provided for @fileSizeMb.
  ///
  /// In en, this message translates to:
  /// **'Size in MB'**
  String get fileSizeMb;

  /// No description provided for @fileDownloading.
  ///
  /// In en, this message translates to:
  /// **'Downloading'**
  String get fileDownloading;

  /// No description provided for @fileRequestingResend.
  ///
  /// In en, this message translates to:
  /// **'Requesting the file from the sender…'**
  String get fileRequestingResend;

  /// No description provided for @fileResuming.
  ///
  /// In en, this message translates to:
  /// **'Resuming…'**
  String get fileResuming;

  /// No description provided for @fileDownloadPaused.
  ///
  /// In en, this message translates to:
  /// **'Download paused'**
  String get fileDownloadPaused;

  /// No description provided for @fileDownloadResumeAction.
  ///
  /// In en, this message translates to:
  /// **'Continue downloading'**
  String get fileDownloadResumeAction;

  /// No description provided for @fileDownloadCancelSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Download stopped. xVeil could not save the cancellation. The download may resume after a restart.'**
  String get fileDownloadCancelSaveFailed;

  /// No description provided for @fileGoneAskResend.
  ///
  /// In en, this message translates to:
  /// **'The sender no longer has this file — ask them to send it again.'**
  String get fileGoneAskResend;

  /// No description provided for @addTabNew.
  ///
  /// In en, this message translates to:
  /// **'New'**
  String get addTabNew;

  /// No description provided for @addTabExisting.
  ///
  /// In en, this message translates to:
  /// **'Existing'**
  String get addTabExisting;

  /// No description provided for @addTabCertificate.
  ///
  /// In en, this message translates to:
  /// **'Certificate'**
  String get addTabCertificate;

  /// No description provided for @addExistingInfo.
  ///
  /// In en, this message translates to:
  /// **'Use the identity’s own password to add it from this device. Chats and settings stay in place.'**
  String get addExistingInfo;

  /// No description provided for @addSpaceLabel.
  ///
  /// In en, this message translates to:
  /// **'Name in this space'**
  String get addSpaceLabel;

  /// No description provided for @addSpaceAttach.
  ///
  /// In en, this message translates to:
  /// **'Add to space'**
  String get addSpaceAttach;

  /// No description provided for @addDifferentPasswords.
  ///
  /// In en, this message translates to:
  /// **'Use different passwords for the identity and space.'**
  String get addDifferentPasswords;

  /// No description provided for @addIdentityTitle.
  ///
  /// In en, this message translates to:
  /// **'Add identity'**
  String get addIdentityTitle;

  /// No description provided for @addIdentitySubtitle.
  ///
  /// In en, this message translates to:
  /// **'Create an identity with its own password. The space password opens all identities in the space.'**
  String get addIdentitySubtitle;

  /// No description provided for @addIdentityCurrentName.
  ///
  /// In en, this message translates to:
  /// **'Name for your current identity'**
  String get addIdentityCurrentName;

  /// No description provided for @addIdentityNewName.
  ///
  /// In en, this message translates to:
  /// **'New identity name'**
  String get addIdentityNewName;

  /// No description provided for @addIdentityNewPassword.
  ///
  /// In en, this message translates to:
  /// **'New identity password'**
  String get addIdentityNewPassword;

  /// No description provided for @addIdentityMasterPassword.
  ///
  /// In en, this message translates to:
  /// **'Space password'**
  String get addIdentityMasterPassword;

  /// No description provided for @addIdentityMasterHint.
  ///
  /// In en, this message translates to:
  /// **'Set a space password the first time you add an identity. Use it again for later additions. It must differ from each identity password.'**
  String get addIdentityMasterHint;

  /// No description provided for @addIdentityCreate.
  ///
  /// In en, this message translates to:
  /// **'Create'**
  String get addIdentityCreate;

  /// No description provided for @addIdentityIncomplete.
  ///
  /// In en, this message translates to:
  /// **'Fill in every field.'**
  String get addIdentityIncomplete;

  /// No description provided for @addIdentityClash.
  ///
  /// In en, this message translates to:
  /// **'Could not add the identity. Check the names and passwords for the identities and space.'**
  String get addIdentityClash;

  /// No description provided for @addIdentityWorking.
  ///
  /// In en, this message translates to:
  /// **'Adding identity…'**
  String get addIdentityWorking;

  /// No description provided for @addIdentityAnonymous.
  ///
  /// In en, this message translates to:
  /// **'Route anonymously'**
  String get addIdentityAnonymous;

  /// No description provided for @addIdentityAnonymousHint.
  ///
  /// In en, this message translates to:
  /// **'Hide this identity\'s network activity through veil\'s overlay so it can\'t be linked to your other identities. Slower.'**
  String get addIdentityAnonymousHint;

  /// No description provided for @settingsKeepAllOnline.
  ///
  /// In en, this message translates to:
  /// **'Keep all identities online'**
  String get settingsKeepAllOnline;

  /// No description provided for @settingsKeepAllOnlineHint.
  ///
  /// In en, this message translates to:
  /// **'Run every identity\'s node at once so switching is instant and none goes offline (the default). Turn off for strict unlinkability — an observer may link always-on identities by their shared device. Mark sensitive identities to route anonymously.'**
  String get settingsKeepAllOnlineHint;

  /// No description provided for @themeTitle.
  ///
  /// In en, this message translates to:
  /// **'Appearance'**
  String get themeTitle;

  /// No description provided for @themeSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Pick a look, or bring one of your own'**
  String get themeSubtitle;

  /// No description provided for @themeBuiltIn.
  ///
  /// In en, this message translates to:
  /// **'That come with xVeil'**
  String get themeBuiltIn;

  /// No description provided for @themeYours.
  ///
  /// In en, this message translates to:
  /// **'Yours'**
  String get themeYours;

  /// No description provided for @themeImport.
  ///
  /// In en, this message translates to:
  /// **'Add a theme somebody sent'**
  String get themeImport;

  /// No description provided for @themeImportHint.
  ///
  /// In en, this message translates to:
  /// **'Paste the text that starts with xveil-theme:v1:'**
  String get themeImportHint;

  /// No description provided for @themeImportBad.
  ///
  /// In en, this message translates to:
  /// **'That is not an xVeil theme.'**
  String get themeImportBad;

  /// No description provided for @themeShare.
  ///
  /// In en, this message translates to:
  /// **'Copy this theme to share it'**
  String get themeShare;

  /// No description provided for @themeShared.
  ///
  /// In en, this message translates to:
  /// **'Copied. Paste it into a chat and it arrives as a theme, ready to put on with one tap.'**
  String get themeShared;

  /// No description provided for @themeMake.
  ///
  /// In en, this message translates to:
  /// **'Make one'**
  String get themeMake;

  /// No description provided for @themeMakeName.
  ///
  /// In en, this message translates to:
  /// **'Name it'**
  String get themeMakeName;

  /// No description provided for @themeMakeDark.
  ///
  /// In en, this message translates to:
  /// **'Dark'**
  String get themeMakeDark;

  /// No description provided for @themeMakeColour.
  ///
  /// In en, this message translates to:
  /// **'Colour'**
  String get themeMakeColour;

  /// No description provided for @themeMakeSave.
  ///
  /// In en, this message translates to:
  /// **'Use this theme'**
  String get themeMakeSave;

  /// No description provided for @themeMakeBackground.
  ///
  /// In en, this message translates to:
  /// **'Background'**
  String get themeMakeBackground;

  /// No description provided for @themeMakeBackgroundFromSeed.
  ///
  /// In en, this message translates to:
  /// **'From the colour'**
  String get themeMakeBackgroundFromSeed;

  /// No description provided for @themeBackgroundSafety.
  ///
  /// In en, this message translates to:
  /// **'Pick any background you like. Text and warnings are moved as little as they must be to stay readable on it — that part is not yours or anyone else’s to set.'**
  String get themeBackgroundSafety;

  /// No description provided for @themeRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove'**
  String get themeRemove;

  /// No description provided for @themeSafety.
  ///
  /// In en, this message translates to:
  /// **'A theme chooses a colour and light or dark, and nothing else. It cannot decide what a warning looks like — the colours of everything else are derived from yours, so a theme from a stranger can make the app unfamiliar but not misleading.'**
  String get themeSafety;

  /// No description provided for @themeInChat.
  ///
  /// In en, this message translates to:
  /// **'A theme'**
  String get themeInChat;

  /// No description provided for @themeInChatUse.
  ///
  /// In en, this message translates to:
  /// **'Use this theme'**
  String get themeInChatUse;

  /// No description provided for @themeInChatInUse.
  ///
  /// In en, this message translates to:
  /// **'In use now'**
  String get themeInChatInUse;

  /// No description provided for @themeInChatSafety.
  ///
  /// In en, this message translates to:
  /// **'Colours only. A theme cannot change what a warning looks like.'**
  String get themeInChatSafety;

  /// No description provided for @themeInChatSampleTheirs.
  ///
  /// In en, this message translates to:
  /// **'How does this look?'**
  String get themeInChatSampleTheirs;

  /// No description provided for @themeInChatSampleMine.
  ///
  /// In en, this message translates to:
  /// **'Like this.'**
  String get themeInChatSampleMine;

  /// No description provided for @themeInChatSampleWarning.
  ///
  /// In en, this message translates to:
  /// **'A warning looks like this'**
  String get themeInChatSampleWarning;

  /// No description provided for @avatarHelpTitle.
  ///
  /// In en, this message translates to:
  /// **'Profile photo'**
  String get avatarHelpTitle;

  /// No description provided for @settingsRecoverySaved.
  ///
  /// In en, this message translates to:
  /// **'Certificate exported on this device'**
  String get settingsRecoverySaved;

  /// No description provided for @settingsRecoveryCheck.
  ///
  /// In en, this message translates to:
  /// **'Certificate export not confirmed'**
  String get settingsRecoveryCheck;

  /// No description provided for @settingsRecoveryNeedsCopy.
  ///
  /// In en, this message translates to:
  /// **'The 24 words alone are not enough'**
  String get settingsRecoveryNeedsCopy;

  /// No description provided for @settingsRecoveryWords.
  ///
  /// In en, this message translates to:
  /// **'Recover with 24 words'**
  String get settingsRecoveryWords;

  /// No description provided for @settingsRecoveryBackupNeeded.
  ///
  /// In en, this message translates to:
  /// **'Backup needed'**
  String get settingsRecoveryBackupNeeded;

  /// No description provided for @settingsRecoveryUnknown.
  ///
  /// In en, this message translates to:
  /// **'Could not verify the recovery method'**
  String get settingsRecoveryUnknown;

  /// No description provided for @batteryWarning.
  ///
  /// In en, this message translates to:
  /// **'High battery use'**
  String get batteryWarning;

  /// No description provided for @batteryMining.
  ///
  /// In en, this message translates to:
  /// **'Turn off background proof of work for this identity. The node will restart and briefly disconnect.'**
  String get batteryMining;

  /// No description provided for @batteryNickname.
  ///
  /// In en, this message translates to:
  /// **'Stop mining for the nickname. To finish later, restart the calculation in nickname settings.'**
  String get batteryNickname;

  /// No description provided for @batteryOptimize.
  ///
  /// In en, this message translates to:
  /// **'Optimize'**
  String get batteryOptimize;

  /// No description provided for @batteryWaitForCall.
  ///
  /// In en, this message translates to:
  /// **'Try again after the call ends.'**
  String get batteryWaitForCall;

  /// No description provided for @batteryFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not disable background computation. Please try again.'**
  String get batteryFailed;

  /// No description provided for @settingsMiningConfirm.
  ///
  /// In en, this message translates to:
  /// **'Enable background computation?'**
  String get settingsMiningConfirm;

  /// No description provided for @settingsMiningDetails.
  ///
  /// In en, this message translates to:
  /// **'This device will look for a stronger proof of work for this identity. Everyday use of xVeil does not require this, and faster connections are not guaranteed.\n\nThe node will restart. Computation uses CPU and drains the battery faster.'**
  String get settingsMiningDetails;

  /// No description provided for @settingsMiningEnable.
  ///
  /// In en, this message translates to:
  /// **'Enable'**
  String get settingsMiningEnable;

  /// No description provided for @settingsRecoveryTitle.
  ///
  /// In en, this message translates to:
  /// **'Restoring this identity'**
  String get settingsRecoveryTitle;

  /// No description provided for @settingsRecoveryByCertificate.
  ///
  /// In en, this message translates to:
  /// **'To restore this identity, keep its certificate and its recovery code or password, if required.'**
  String get settingsRecoveryByCertificate;

  /// No description provided for @settingsRecoveryCertificateMissing.
  ///
  /// In en, this message translates to:
  /// **'This device has no record of saving the certificate to a file. If you saved it during setup or on another device, check that the file and separate code are available. If you do not have the file, save the certificate under Devices.'**
  String get settingsRecoveryCertificateMissing;

  /// No description provided for @settingsRecoveryBundleNoCopy.
  ///
  /// In en, this message translates to:
  /// **'Your 24 words open this identity\'s key, but they do not reproduce it: half of that key exists only inside this device. Export a recovery certificate to have a copy that does.'**
  String get settingsRecoveryBundleNoCopy;

  /// No description provided for @settingsRecoveryPhraseOnly.
  ///
  /// In en, this message translates to:
  /// **'This identity comes from your 24 words, and those words restore it exactly.'**
  String get settingsRecoveryPhraseOnly;

  /// No description provided for @settingsRecoveryNothing.
  ///
  /// In en, this message translates to:
  /// **'Nothing off this device restores this identity. Keep an archive with the identity in it, or export a recovery certificate.'**
  String get settingsRecoveryNothing;

  /// No description provided for @settingsRecoveryUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Could not verify this identity’s recovery data. Do not delete this identity or rely on the recovery phrase alone. Check that your saved archive or recovery certificate and its secret are available.'**
  String get settingsRecoveryUnavailable;

  /// No description provided for @settingsAnonymousRouting.
  ///
  /// In en, this message translates to:
  /// **'Anonymous routing (onion)'**
  String get settingsAnonymousRouting;

  /// No description provided for @settingsAnonymousEnabledHint.
  ///
  /// In en, this message translates to:
  /// **'now routes over onion — applies on its next start'**
  String get settingsAnonymousEnabledHint;

  /// No description provided for @settingsAnonymousDisabledHint.
  ///
  /// In en, this message translates to:
  /// **'no longer routes over onion — applies on its next start'**
  String get settingsAnonymousDisabledHint;

  /// No description provided for @settingsLazyMining.
  ///
  /// In en, this message translates to:
  /// **'Background computation (PoW)'**
  String get settingsLazyMining;

  /// No description provided for @settingsLazyMiningEnabledHint.
  ///
  /// In en, this message translates to:
  /// **'The node searches for a stronger proof of work. This uses CPU and drains the battery faster.'**
  String get settingsLazyMiningEnabledHint;

  /// No description provided for @settingsLazyMiningDisabledHint.
  ///
  /// In en, this message translates to:
  /// **'Uses more battery. Not needed for messages or calls.'**
  String get settingsLazyMiningDisabledHint;

  /// No description provided for @settingsManageIdentities.
  ///
  /// In en, this message translates to:
  /// **'Manage identities'**
  String get settingsManageIdentities;

  /// No description provided for @manageTitle.
  ///
  /// In en, this message translates to:
  /// **'Manage identities'**
  String get manageTitle;

  /// No description provided for @manageActive.
  ///
  /// In en, this message translates to:
  /// **'active'**
  String get manageActive;

  /// No description provided for @manageAnonOn.
  ///
  /// In en, this message translates to:
  /// **'Route anonymously'**
  String get manageAnonOn;

  /// No description provided for @manageAnonOff.
  ///
  /// In en, this message translates to:
  /// **'Stop routing anonymously'**
  String get manageAnonOff;

  /// No description provided for @manageBind.
  ///
  /// In en, this message translates to:
  /// **'Bind existing identity'**
  String get manageBind;

  /// No description provided for @manageBindHint.
  ///
  /// In en, this message translates to:
  /// **'Add an identity you already have to this master'**
  String get manageBindHint;

  /// No description provided for @manageBindBody.
  ///
  /// In en, this message translates to:
  /// **'Enter the identity\'s own password to add it to this master. The identity is shared, not copied — it stays reachable by its own password too.'**
  String get manageBindBody;

  /// No description provided for @manageBindPassword.
  ///
  /// In en, this message translates to:
  /// **'Identity password'**
  String get manageBindPassword;

  /// No description provided for @manageBindLabel.
  ///
  /// In en, this message translates to:
  /// **'Name in this master'**
  String get manageBindLabel;

  /// No description provided for @manageBindError.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t bind — wrong password, it\'s a master, or that name/identity is already here.'**
  String get manageBindError;

  /// No description provided for @manageUnbind.
  ///
  /// In en, this message translates to:
  /// **'Unbind from this master'**
  String get manageUnbind;

  /// No description provided for @manageUnbindBody.
  ///
  /// In en, this message translates to:
  /// **'Removes this identity from this master only. Its space is NOT deleted — it still opens by its own password and from any other master that lists it.'**
  String get manageUnbindBody;

  /// No description provided for @manageUnbindLastError.
  ///
  /// In en, this message translates to:
  /// **'Can\'t unbind the last identity. Delete it, or clear all data, instead.'**
  String get manageUnbindLastError;

  /// No description provided for @manageDelete.
  ///
  /// In en, this message translates to:
  /// **'Delete identity'**
  String get manageDelete;

  /// No description provided for @manageDeleteBody.
  ///
  /// In en, this message translates to:
  /// **'Permanently and irreversibly erases this identity — its keys, contacts, messages and files are scrubbed from the container. This cannot be undone.'**
  String get manageDeleteBody;

  /// No description provided for @manageDeleteLastError.
  ///
  /// In en, this message translates to:
  /// **'Can\'t delete the last identity. Use \'Clear all data\' to remove everything.'**
  String get manageDeleteLastError;

  /// No description provided for @settingsDecoyMaster.
  ///
  /// In en, this message translates to:
  /// **'Set up decoy access'**
  String get settingsDecoyMaster;

  /// No description provided for @decoyTitle.
  ///
  /// In en, this message translates to:
  /// **'Decoy (duress) access'**
  String get decoyTitle;

  /// No description provided for @decoySubtitle.
  ///
  /// In en, this message translates to:
  /// **'A separate password that opens only the identities you select below.'**
  String get decoySubtitle;

  /// No description provided for @decoyWarning.
  ///
  /// In en, this message translates to:
  /// **'Anyone you give this password to sees the FULL content of every identity you tick. Include only genuinely safe ones.'**
  String get decoyWarning;

  /// No description provided for @decoyPassword.
  ///
  /// In en, this message translates to:
  /// **'Duress password'**
  String get decoyPassword;

  /// No description provided for @decoyInclude.
  ///
  /// In en, this message translates to:
  /// **'Identities to show under duress'**
  String get decoyInclude;

  /// No description provided for @decoyCreate.
  ///
  /// In en, this message translates to:
  /// **'Create decoy access'**
  String get decoyCreate;

  /// No description provided for @decoyCreated.
  ///
  /// In en, this message translates to:
  /// **'Decoy access created.'**
  String get decoyCreated;

  /// No description provided for @decoyPickOne.
  ///
  /// In en, this message translates to:
  /// **'Select at least one identity.'**
  String get decoyPickOne;

  /// No description provided for @decoyClash.
  ///
  /// In en, this message translates to:
  /// **'Could not create the duress master. Try again or choose a different password.'**
  String get decoyClash;

  /// No description provided for @languageSystem.
  ///
  /// In en, this message translates to:
  /// **'System default'**
  String get languageSystem;

  /// No description provided for @chatRequestTitle.
  ///
  /// In en, this message translates to:
  /// **'This contact wants to connect'**
  String get chatRequestTitle;

  /// No description provided for @actionAccept.
  ///
  /// In en, this message translates to:
  /// **'Accept'**
  String get actionAccept;

  /// No description provided for @actionBlock.
  ///
  /// In en, this message translates to:
  /// **'Block'**
  String get actionBlock;

  /// No description provided for @actionOpen.
  ///
  /// In en, this message translates to:
  /// **'Open'**
  String get actionOpen;

  /// No description provided for @inviteAddContact.
  ///
  /// In en, this message translates to:
  /// **'Add a contact'**
  String get inviteAddContact;

  /// No description provided for @inviteShowToContact.
  ///
  /// In en, this message translates to:
  /// **'Show this to your contact'**
  String get inviteShowToContact;

  /// No description provided for @inviteTooLarge.
  ///
  /// In en, this message translates to:
  /// **'invite too large'**
  String get inviteTooLarge;

  /// No description provided for @inviteCopied.
  ///
  /// In en, this message translates to:
  /// **'Invite copied'**
  String get inviteCopied;

  /// No description provided for @inviteIsSelf.
  ///
  /// In en, this message translates to:
  /// **'That\'s your own invite — you can\'t add yourself.'**
  String get inviteIsSelf;

  /// No description provided for @inviteCopyMine.
  ///
  /// In en, this message translates to:
  /// **'Copy my invite'**
  String get inviteCopyMine;

  /// No description provided for @identityDetails.
  ///
  /// In en, this message translates to:
  /// **'Identity details'**
  String get identityDetails;

  /// No description provided for @identityPublicKey.
  ///
  /// In en, this message translates to:
  /// **'public key'**
  String get identityPublicKey;

  /// No description provided for @identityAlgo.
  ///
  /// In en, this message translates to:
  /// **'algorithm'**
  String get identityAlgo;

  /// No description provided for @invitePasteTheirs.
  ///
  /// In en, this message translates to:
  /// **'Paste their invite'**
  String get invitePasteTheirs;

  /// No description provided for @inviteScanTooltip.
  ///
  /// In en, this message translates to:
  /// **'Scan QR with camera'**
  String get inviteScanTooltip;

  /// No description provided for @scanTitle.
  ///
  /// In en, this message translates to:
  /// **'Scan invite'**
  String get scanTitle;

  /// No description provided for @scanHint.
  ///
  /// In en, this message translates to:
  /// **'Point the camera at a contact\'s invite QR code'**
  String get scanHint;

  /// No description provided for @scanUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Camera unavailable — paste the invite instead'**
  String get scanUnavailable;

  /// No description provided for @scanNotInvite.
  ///
  /// In en, this message translates to:
  /// **'That QR is not an xVeil invite'**
  String get scanNotInvite;

  /// No description provided for @scanTorchOn.
  ///
  /// In en, this message translates to:
  /// **'Turn torch on'**
  String get scanTorchOn;

  /// No description provided for @scanTorchOff.
  ///
  /// In en, this message translates to:
  /// **'Turn torch off'**
  String get scanTorchOff;

  /// No description provided for @inviteAddButton.
  ///
  /// In en, this message translates to:
  /// **'Add contact'**
  String get inviteAddButton;

  /// No description provided for @inviteInvalid.
  ///
  /// In en, this message translates to:
  /// **'That is not a valid xVeil invite'**
  String get inviteInvalid;

  /// No description provided for @networkRouteTitle.
  ///
  /// In en, this message translates to:
  /// **'Route traffic (Proxy / VPN)'**
  String get networkRouteTitle;

  /// No description provided for @networkRouteSubActive.
  ///
  /// In en, this message translates to:
  /// **'Routing active'**
  String get networkRouteSubActive;

  /// No description provided for @networkRouteSubIdle.
  ///
  /// In en, this message translates to:
  /// **'Route your traffic through veil'**
  String get networkRouteSubIdle;

  /// No description provided for @routeTitle.
  ///
  /// In en, this message translates to:
  /// **'Route traffic'**
  String get routeTitle;

  /// No description provided for @routeSocks5Title.
  ///
  /// In en, this message translates to:
  /// **'Route my traffic (SOCKS5)'**
  String get routeSocks5Title;

  /// No description provided for @routeSocks5Hint.
  ///
  /// In en, this message translates to:
  /// **'Bind a local SOCKS5 proxy and tunnel its traffic through veil to an exit node. Point a browser or system proxy at it to evade censorship and hide your location.'**
  String get routeSocks5Hint;

  /// No description provided for @routeListenLabel.
  ///
  /// In en, this message translates to:
  /// **'Local SOCKS5 address'**
  String get routeListenLabel;

  /// No description provided for @routeListenHint.
  ///
  /// In en, this message translates to:
  /// **'Loopback only (e.g. 127.0.0.1:1080) — keeps the proxy private to this device.'**
  String get routeListenHint;

  /// No description provided for @routeListenInvalid.
  ///
  /// In en, this message translates to:
  /// **'Use a loopback host:port, e.g. 127.0.0.1:1080'**
  String get routeListenInvalid;

  /// No description provided for @routeExitNodeLabel.
  ///
  /// In en, this message translates to:
  /// **'Exit node id (64-hex)'**
  String get routeExitNodeLabel;

  /// No description provided for @routeExitNodeHint.
  ///
  /// In en, this message translates to:
  /// **'node_id of an exit you trust — e.g. one of your own nodes from “My nodes”.'**
  String get routeExitNodeHint;

  /// No description provided for @routeExitNodeInvalid.
  ///
  /// In en, this message translates to:
  /// **'Must be a 64-character hex node id'**
  String get routeExitNodeInvalid;

  /// No description provided for @routeNeedExit.
  ///
  /// In en, this message translates to:
  /// **'Set an exit node id to route through'**
  String get routeNeedExit;

  /// No description provided for @routeProxyAddress.
  ///
  /// In en, this message translates to:
  /// **'Point your apps / browser at {addr}'**
  String routeProxyAddress(String addr);

  /// No description provided for @routeServeTitle.
  ///
  /// In en, this message translates to:
  /// **'Be an exit node'**
  String get routeServeTitle;

  /// No description provided for @routeServeHint.
  ///
  /// In en, this message translates to:
  /// **'Let other peers route their traffic out to the internet through this node. More exits make the network more censorship-resistant — but traffic will appear to originate from this device.'**
  String get routeServeHint;

  /// No description provided for @routeAllowPrivate.
  ///
  /// In en, this message translates to:
  /// **'Allow private networks (advanced)'**
  String get routeAllowPrivate;

  /// No description provided for @routeAllowPrivateHint.
  ///
  /// In en, this message translates to:
  /// **'Let the exit reach loopback / RFC1918 / link-local addresses. Leave OFF on any public exit — it prevents reaching internal services and cloud metadata endpoints.'**
  String get routeAllowPrivateHint;

  /// No description provided for @routeAppliesNextStart.
  ///
  /// In en, this message translates to:
  /// **'Changes apply the next time the node starts.'**
  String get routeAppliesNextStart;

  /// No description provided for @vpnTitle.
  ///
  /// In en, this message translates to:
  /// **'System VPN'**
  String get vpnTitle;

  /// No description provided for @vpnHint.
  ///
  /// In en, this message translates to:
  /// **'Route device traffic through a veil exit. VPN starts its local SOCKS5 transport automatically; the separate SOCKS5 switch is only for direct proxy use.'**
  String get vpnHint;

  /// No description provided for @vpnStatusRunning.
  ///
  /// In en, this message translates to:
  /// **'Packet tunnel active'**
  String get vpnStatusRunning;

  /// No description provided for @vpnStatusStarting.
  ///
  /// In en, this message translates to:
  /// **'Starting packet tunnel…'**
  String get vpnStatusStarting;

  /// No description provided for @vpnStatusStopping.
  ///
  /// In en, this message translates to:
  /// **'Stopping packet tunnel…'**
  String get vpnStatusStopping;

  /// No description provided for @vpnStatusStopped.
  ///
  /// In en, this message translates to:
  /// **'Packet tunnel stopped'**
  String get vpnStatusStopped;

  /// No description provided for @vpnStatusError.
  ///
  /// In en, this message translates to:
  /// **'Packet tunnel error'**
  String get vpnStatusError;

  /// No description provided for @vpnStatusUnsupported.
  ///
  /// In en, this message translates to:
  /// **'Packet tunnel unavailable in this build'**
  String get vpnStatusUnsupported;

  /// No description provided for @vpnUnsupportedDetail.
  ///
  /// In en, this message translates to:
  /// **'This platform build has no native packet-tunnel engine yet. SOCKS5 remains available; xVeil will not claim that a VPN is active.'**
  String get vpnUnsupportedDetail;

  /// No description provided for @vpnRouteMode.
  ///
  /// In en, this message translates to:
  /// **'Traffic selection'**
  String get vpnRouteMode;

  /// No description provided for @vpnRouteAll.
  ///
  /// In en, this message translates to:
  /// **'All traffic'**
  String get vpnRouteAll;

  /// No description provided for @vpnRouteInclude.
  ///
  /// In en, this message translates to:
  /// **'Only selected subnets'**
  String get vpnRouteInclude;

  /// No description provided for @vpnRouteExclude.
  ///
  /// In en, this message translates to:
  /// **'All except selected subnets'**
  String get vpnRouteExclude;

  /// No description provided for @vpnApplicationRouting.
  ///
  /// In en, this message translates to:
  /// **'Applications using VPN'**
  String get vpnApplicationRouting;

  /// No description provided for @vpnApplicationAll.
  ///
  /// In en, this message translates to:
  /// **'All applications'**
  String get vpnApplicationAll;

  /// No description provided for @vpnApplicationOnlySelected.
  ///
  /// In en, this message translates to:
  /// **'Only selected applications'**
  String get vpnApplicationOnlySelected;

  /// No description provided for @vpnApplicationOnlySelectedHint.
  ///
  /// In en, this message translates to:
  /// **'Only the selected Android applications enter the tunnel; all other applications use the normal network.'**
  String get vpnApplicationOnlySelectedHint;

  /// No description provided for @vpnApplicationUnsupported.
  ///
  /// In en, this message translates to:
  /// **'Per-application routing is available on Android. Consumer iOS/macOS VPNs do not expose the source application; Linux and Windows need a future process-routing backend.'**
  String get vpnApplicationUnsupported;

  /// No description provided for @vpnApplicationSelect.
  ///
  /// In en, this message translates to:
  /// **'Select apps'**
  String get vpnApplicationSelect;

  /// No description provided for @vpnApplicationNoneSelected.
  ///
  /// In en, this message translates to:
  /// **'Select at least one application'**
  String get vpnApplicationNoneSelected;

  /// No description provided for @vpnApplicationSelectedCount.
  ///
  /// In en, this message translates to:
  /// **'{count} applications selected'**
  String vpnApplicationSelectedCount(Object count);

  /// No description provided for @vpnApplicationPickerTitle.
  ///
  /// In en, this message translates to:
  /// **'Applications using VPN'**
  String get vpnApplicationPickerTitle;

  /// No description provided for @vpnApplicationPickerEmpty.
  ///
  /// In en, this message translates to:
  /// **'No launchable applications are visible to Android.'**
  String get vpnApplicationPickerEmpty;

  /// No description provided for @vpnApplicationSearchEmpty.
  ///
  /// In en, this message translates to:
  /// **'No applications match this search.'**
  String get vpnApplicationSearchEmpty;

  /// No description provided for @vpnApplicationLoadError.
  ///
  /// In en, this message translates to:
  /// **'Could not list applications: {error}'**
  String vpnApplicationLoadError(Object error);

  /// No description provided for @oproxyCatalogTitle.
  ///
  /// In en, this message translates to:
  /// **'oproxy exits'**
  String get oproxyCatalogTitle;

  /// No description provided for @oproxyAddTitle.
  ///
  /// In en, this message translates to:
  /// **'Add oproxy'**
  String get oproxyAddTitle;

  /// No description provided for @oproxyEditTitle.
  ///
  /// In en, this message translates to:
  /// **'Edit oproxy'**
  String get oproxyEditTitle;

  /// No description provided for @oproxyShareTitle.
  ///
  /// In en, this message translates to:
  /// **'Share {name}'**
  String oproxyShareTitle(Object name);

  /// No description provided for @oproxyShareAdmissionHint.
  ///
  /// In en, this message translates to:
  /// **'The link says which node to route through. Whether they may is decided on the server: add their node id to the exit\'s allowlist, or the link will get them refused.'**
  String get oproxyShareAdmissionHint;

  /// No description provided for @oproxyShareSend.
  ///
  /// In en, this message translates to:
  /// **'Send to a contact'**
  String get oproxyShareSend;

  /// No description provided for @oproxyShareSent.
  ///
  /// In en, this message translates to:
  /// **'Sent to {name}'**
  String oproxyShareSent(Object name);

  /// No description provided for @oproxyShareNoContacts.
  ///
  /// In en, this message translates to:
  /// **'No contacts to send it to yet'**
  String get oproxyShareNoContacts;

  /// No description provided for @oproxyShareNotAccepted.
  ///
  /// In en, this message translates to:
  /// **'That contact has not accepted yet, so nothing was sent'**
  String get oproxyShareNotAccepted;

  /// No description provided for @oproxyShareSendRefused.
  ///
  /// In en, this message translates to:
  /// **'The link was not sent or saved. Try again.'**
  String get oproxyShareSendRefused;

  /// No description provided for @oproxyShareSendUnconfirmed.
  ///
  /// In en, this message translates to:
  /// **'The link was saved in the chat, but network submission was not confirmed. Check the chat before resending.'**
  String get oproxyShareSendUnconfirmed;

  /// No description provided for @oproxyName.
  ///
  /// In en, this message translates to:
  /// **'Name'**
  String get oproxyName;

  /// No description provided for @oproxyEmpty.
  ///
  /// In en, this message translates to:
  /// **'Add at least one oproxy exit first.'**
  String get oproxyEmpty;

  /// No description provided for @oproxyNoDefault.
  ///
  /// In en, this message translates to:
  /// **'No default oproxy is configured'**
  String get oproxyNoDefault;

  /// No description provided for @oproxyDefaultSummary.
  ///
  /// In en, this message translates to:
  /// **'Default chain: {count} exits'**
  String oproxyDefaultSummary(Object count);

  /// No description provided for @oproxyDefaultOrderTitle.
  ///
  /// In en, this message translates to:
  /// **'Default oproxy and fallbacks'**
  String get oproxyDefaultOrderTitle;

  /// No description provided for @oproxyDefaultOrderAction.
  ///
  /// In en, this message translates to:
  /// **'Configure default and fallbacks'**
  String get oproxyDefaultOrderAction;

  /// No description provided for @oproxyPrimary.
  ///
  /// In en, this message translates to:
  /// **'Primary oproxy'**
  String get oproxyPrimary;

  /// No description provided for @oproxyUseDefault.
  ///
  /// In en, this message translates to:
  /// **'Use default chain'**
  String get oproxyUseDefault;

  /// No description provided for @oproxyVpnRouteTitle.
  ///
  /// In en, this message translates to:
  /// **'Main VPN oproxy chain'**
  String get oproxyVpnRouteTitle;

  /// No description provided for @oproxyRouteSummary.
  ///
  /// In en, this message translates to:
  /// **'{primary} + {fallbacks} fallbacks'**
  String oproxyRouteSummary(Object fallbacks, Object primary);

  /// No description provided for @oproxyRouteSummaryNoFailover.
  ///
  /// In en, this message translates to:
  /// **'{primary} — fallbacks off'**
  String oproxyRouteSummaryNoFailover(Object primary);

  /// No description provided for @oproxyAutoFailover.
  ///
  /// In en, this message translates to:
  /// **'Automatic oproxy failover'**
  String get oproxyAutoFailover;

  /// No description provided for @oproxyAutoFailoverHint.
  ///
  /// In en, this message translates to:
  /// **'New connections try the next exit when the primary cannot open a route. Existing connections stay on their current exit.'**
  String get oproxyAutoFailoverHint;

  /// No description provided for @oproxyApplicationRoutesTitle.
  ///
  /// In en, this message translates to:
  /// **'Application oproxy routes'**
  String get oproxyApplicationRoutesTitle;

  /// No description provided for @oproxyApplicationRoutesEmpty.
  ///
  /// In en, this message translates to:
  /// **'No applications are selected for this VPN.'**
  String get oproxyApplicationRoutesEmpty;

  /// No description provided for @oproxyApplicationRoutesCount.
  ///
  /// In en, this message translates to:
  /// **'{count} application overrides'**
  String oproxyApplicationRoutesCount(Object count);

  /// No description provided for @vpnIncludedCidrs.
  ///
  /// In en, this message translates to:
  /// **'Included subnets'**
  String get vpnIncludedCidrs;

  /// No description provided for @vpnExcludedCidrs.
  ///
  /// In en, this message translates to:
  /// **'Excluded subnets'**
  String get vpnExcludedCidrs;

  /// No description provided for @vpnCidrsHint.
  ///
  /// In en, this message translates to:
  /// **'One IPv4 or IPv6 CIDR per line, e.g. 10.20.0.0/16'**
  String get vpnCidrsHint;

  /// No description provided for @vpnCidrsInvalid.
  ///
  /// In en, this message translates to:
  /// **'Every route must be a valid IPv4 or IPv6 CIDR'**
  String get vpnCidrsInvalid;

  /// No description provided for @vpnIncludedCountries.
  ///
  /// In en, this message translates to:
  /// **'Countries routed through VPN (GeoIP)'**
  String get vpnIncludedCountries;

  /// No description provided for @vpnExcludedCountries.
  ///
  /// In en, this message translates to:
  /// **'Countries bypassing VPN (GeoIP)'**
  String get vpnExcludedCountries;

  /// No description provided for @vpnCountriesHint.
  ///
  /// In en, this message translates to:
  /// **'Two-letter country codes separated by spaces or commas, e.g. KZ, RU. Uses the bundled IPdeny snapshot; GeoIP is approximate.'**
  String get vpnCountriesHint;

  /// No description provided for @vpnCountriesInvalid.
  ///
  /// In en, this message translates to:
  /// **'Use two-letter country codes such as KZ'**
  String get vpnCountriesInvalid;

  /// No description provided for @vpnRouteDns.
  ///
  /// In en, this message translates to:
  /// **'Route DNS through VPN'**
  String get vpnRouteDns;

  /// No description provided for @vpnRouteDnsHint.
  ///
  /// In en, this message translates to:
  /// **'Install the selected DNS servers on the tunnel interface to prevent resolver leaks.'**
  String get vpnRouteDnsHint;

  /// No description provided for @vpnDnsServers.
  ///
  /// In en, this message translates to:
  /// **'DNS servers'**
  String get vpnDnsServers;

  /// No description provided for @vpnDnsHint.
  ///
  /// In en, this message translates to:
  /// **'One IPv4 or IPv6 address per line'**
  String get vpnDnsHint;

  /// No description provided for @vpnDnsInvalid.
  ///
  /// In en, this message translates to:
  /// **'Every DNS server must be an IP address'**
  String get vpnDnsInvalid;

  /// No description provided for @vpnAllowLan.
  ///
  /// In en, this message translates to:
  /// **'Allow local network'**
  String get vpnAllowLan;

  /// No description provided for @vpnAllowLanHint.
  ///
  /// In en, this message translates to:
  /// **'Keep private and link-local subnets reachable outside the tunnel.'**
  String get vpnAllowLanHint;

  /// No description provided for @vpnMtu.
  ///
  /// In en, this message translates to:
  /// **'Tunnel MTU'**
  String get vpnMtu;

  /// No description provided for @vpnMtuHint.
  ///
  /// In en, this message translates to:
  /// **'1280–9000; 1280 is safe across IPv4 and IPv6 paths'**
  String get vpnMtuHint;

  /// No description provided for @vpnMtuInvalid.
  ///
  /// In en, this message translates to:
  /// **'MTU must be between 1280 and 9000'**
  String get vpnMtuInvalid;

  /// No description provided for @vpnNeedsListen.
  ///
  /// In en, this message translates to:
  /// **'The local SOCKS5 address must be a loopback host:port, for example 127.0.0.1:1080. The VPN listens there itself.'**
  String get vpnNeedsListen;

  /// No description provided for @vpnStartAlreadyRunning.
  ///
  /// In en, this message translates to:
  /// **'A tunnel from a previous session is still shutting down. Try again in a moment.'**
  String get vpnStartAlreadyRunning;

  /// No description provided for @vpnStartInvalidArgument.
  ///
  /// In en, this message translates to:
  /// **'The packet engine rejected one of the settings — check the local SOCKS5 address, the DNS servers and the MTU.'**
  String get vpnStartInvalidArgument;

  /// No description provided for @vpnStartClosed.
  ///
  /// In en, this message translates to:
  /// **'The packet engine is shut down. Restart the app and try again.'**
  String get vpnStartClosed;

  /// No description provided for @vpnStartRefused.
  ///
  /// In en, this message translates to:
  /// **'The packet engine refused to start.'**
  String get vpnStartRefused;

  /// No description provided for @vpnStartWorkersStranded.
  ///
  /// In en, this message translates to:
  /// **'Too many engine threads from earlier sessions are stuck, so starting another would make it worse. Restart the app.'**
  String get vpnStartWorkersStranded;

  /// No description provided for @vpnStartStoppedDuringStartup.
  ///
  /// In en, this message translates to:
  /// **'The tunnel started and stopped again before it carried anything.'**
  String get vpnStartStoppedDuringStartup;

  /// No description provided for @vpnStartSelectorMissing.
  ///
  /// In en, this message translates to:
  /// **'Android did not provide what per-application routing needs. Route all traffic instead, or try again.'**
  String get vpnStartSelectorMissing;

  /// No description provided for @vpnStartEngineMissing.
  ///
  /// In en, this message translates to:
  /// **'This build has no packet engine, so the system VPN cannot run.'**
  String get vpnStartEngineMissing;

  /// No description provided for @vpnNeedsProxy.
  ///
  /// In en, this message translates to:
  /// **'Select a valid exit node first. VPN starts its SOCKS5 transport automatically.'**
  String get vpnNeedsProxy;

  /// No description provided for @vpnStart.
  ///
  /// In en, this message translates to:
  /// **'Start VPN'**
  String get vpnStart;

  /// No description provided for @vpnStop.
  ///
  /// In en, this message translates to:
  /// **'Stop VPN'**
  String get vpnStop;

  /// No description provided for @networkNodesTitle.
  ///
  /// In en, this message translates to:
  /// **'My nodes'**
  String get networkNodesTitle;

  /// No description provided for @networkNodesSub.
  ///
  /// In en, this message translates to:
  /// **'Add a node over SSH, run ogate/oproxy'**
  String get networkNodesSub;

  /// No description provided for @networkNodesSubCount.
  ///
  /// In en, this message translates to:
  /// **'{count} nodes'**
  String networkNodesSubCount(int count);

  /// No description provided for @nodesTitle.
  ///
  /// In en, this message translates to:
  /// **'My nodes'**
  String get nodesTitle;

  /// No description provided for @nodesEmpty.
  ///
  /// In en, this message translates to:
  /// **'No nodes yet'**
  String get nodesEmpty;

  /// No description provided for @nodesEmptyHint.
  ///
  /// In en, this message translates to:
  /// **'Add a server you run as an exit / relay — then route your traffic through it from “Route traffic”.'**
  String get nodesEmptyHint;

  /// No description provided for @nodesAdd.
  ///
  /// In en, this message translates to:
  /// **'Add node'**
  String get nodesAdd;

  /// No description provided for @nodesAddChoiceTitle.
  ///
  /// In en, this message translates to:
  /// **'What kind of node are you adding?'**
  String get nodesAddChoiceTitle;

  /// No description provided for @nodesAddExisting.
  ///
  /// In en, this message translates to:
  /// **'Add an existing node'**
  String get nodesAddExisting;

  /// No description provided for @nodesAddExistingHint.
  ///
  /// In en, this message translates to:
  /// **'Register a node that is already installed and has a node id.'**
  String get nodesAddExistingHint;

  /// No description provided for @nodesAddExistingFieldsHint.
  ///
  /// In en, this message translates to:
  /// **'Required: label and node ID. SSH fields are optional and only needed to manage the server. A password or key can be saved below in xVeil\'s encrypted storage.'**
  String get nodesAddExistingFieldsHint;

  /// No description provided for @nodesBootstrapNew.
  ///
  /// In en, this message translates to:
  /// **'Bootstrap a new node over SSH'**
  String get nodesBootstrapNew;

  /// No description provided for @nodesBootstrapNewHint.
  ///
  /// In en, this message translates to:
  /// **'Install veil on a Linux server; its node id will be saved automatically.'**
  String get nodesBootstrapNewHint;

  /// No description provided for @nodesBootstrapFieldsHint.
  ///
  /// In en, this message translates to:
  /// **'Required: label, SSH host, and SSH user. The port defaults to 22. A password or key can be saved below; the node ID is saved after provisioning.'**
  String get nodesBootstrapFieldsHint;

  /// No description provided for @nodesBootstrapContinue.
  ///
  /// In en, this message translates to:
  /// **'Continue to provisioning'**
  String get nodesBootstrapContinue;

  /// No description provided for @nodeEdit.
  ///
  /// In en, this message translates to:
  /// **'Edit node'**
  String get nodeEdit;

  /// No description provided for @nodeLabelLabel.
  ///
  /// In en, this message translates to:
  /// **'Label *'**
  String get nodeLabelLabel;

  /// No description provided for @nodeLabelRequired.
  ///
  /// In en, this message translates to:
  /// **'Enter a label'**
  String get nodeLabelRequired;

  /// No description provided for @nodeIdLabel.
  ///
  /// In en, this message translates to:
  /// **'Node ID (64 hex, optional)'**
  String get nodeIdLabel;

  /// No description provided for @nodeIdRequiredLabel.
  ///
  /// In en, this message translates to:
  /// **'Node ID (64 hex) *'**
  String get nodeIdRequiredLabel;

  /// No description provided for @nodeIdHintText.
  ///
  /// In en, this message translates to:
  /// **'The node\'s veil id — lets you route your traffic through it.'**
  String get nodeIdHintText;

  /// No description provided for @nodeIdInvalid.
  ///
  /// In en, this message translates to:
  /// **'Must be a 64-character hex node id'**
  String get nodeIdInvalid;

  /// No description provided for @nodeIdRequired.
  ///
  /// In en, this message translates to:
  /// **'Enter the existing node\'s 64-character node id'**
  String get nodeIdRequired;

  /// No description provided for @nodeSshHostLabel.
  ///
  /// In en, this message translates to:
  /// **'SSH host (optional)'**
  String get nodeSshHostLabel;

  /// No description provided for @nodeSshHostRequiredLabel.
  ///
  /// In en, this message translates to:
  /// **'SSH host *'**
  String get nodeSshHostRequiredLabel;

  /// No description provided for @nodeSshHostRequired.
  ///
  /// In en, this message translates to:
  /// **'Enter the SSH host for the new server'**
  String get nodeSshHostRequired;

  /// No description provided for @nodeSshPortLabel.
  ///
  /// In en, this message translates to:
  /// **'SSH port (defaults to 22)'**
  String get nodeSshPortLabel;

  /// No description provided for @nodeSshUserLabel.
  ///
  /// In en, this message translates to:
  /// **'SSH user (optional)'**
  String get nodeSshUserLabel;

  /// No description provided for @nodeSshUserRequiredLabel.
  ///
  /// In en, this message translates to:
  /// **'SSH user *'**
  String get nodeSshUserRequiredLabel;

  /// No description provided for @nodeSshUserRequired.
  ///
  /// In en, this message translates to:
  /// **'Enter the SSH user for the new server'**
  String get nodeSshUserRequired;

  /// No description provided for @actionSave.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get actionSave;

  /// No description provided for @nodeRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove node'**
  String get nodeRemove;

  /// No description provided for @nodeRemoveConfirm.
  ///
  /// In en, this message translates to:
  /// **'Remove this node from your list? The remote server is not touched.'**
  String get nodeRemoveConfirm;

  /// No description provided for @nodeUseAsExit.
  ///
  /// In en, this message translates to:
  /// **'Use as routing exit'**
  String get nodeUseAsExit;

  /// No description provided for @nodeUseAsExitDone.
  ///
  /// In en, this message translates to:
  /// **'Set as your SOCKS5 routing exit'**
  String get nodeUseAsExitDone;

  /// No description provided for @nodeNeedsNodeId.
  ///
  /// In en, this message translates to:
  /// **'Add the node id to route through this node'**
  String get nodeNeedsNodeId;

  /// No description provided for @nodeProvision.
  ///
  /// In en, this message translates to:
  /// **'Provision veil node over SSH'**
  String get nodeProvision;

  /// No description provided for @nodeManage.
  ///
  /// In en, this message translates to:
  /// **'Manage node'**
  String get nodeManage;

  /// No description provided for @nodeInventory.
  ///
  /// In en, this message translates to:
  /// **'Inspect installation and status'**
  String get nodeInventory;

  /// No description provided for @nodeShareEntry.
  ///
  /// In en, this message translates to:
  /// **'Share a way into the network'**
  String get nodeShareEntry;

  /// No description provided for @nodeShareEntryHint.
  ///
  /// In en, this message translates to:
  /// **'Asks the node how it can be reached, then hands that over. The link adds this node as an ENTRY POINT: no contact, no chat, and nothing about who shared it.'**
  String get nodeShareEntryHint;

  /// No description provided for @nodeShareEntryTitle.
  ///
  /// In en, this message translates to:
  /// **'Entry point: {name}'**
  String nodeShareEntryTitle(Object name);

  /// No description provided for @nodeShareEntryNone.
  ///
  /// In en, this message translates to:
  /// **'This node did not give an address anybody could dial'**
  String get nodeShareEntryNone;

  /// No description provided for @fleetUpdateTitle.
  ///
  /// In en, this message translates to:
  /// **'Node updates'**
  String get fleetUpdateTitle;

  /// No description provided for @fleetUpdateCheck.
  ///
  /// In en, this message translates to:
  /// **'Check the nodes'**
  String get fleetUpdateCheck;

  /// No description provided for @fleetUpdateApply.
  ///
  /// In en, this message translates to:
  /// **'Update {count} node(s)'**
  String fleetUpdateApply(Object count);

  /// No description provided for @fleetUpdateCurrent.
  ///
  /// In en, this message translates to:
  /// **'Up to date'**
  String get fleetUpdateCurrent;

  /// No description provided for @fleetUpdateUnreachable.
  ///
  /// In en, this message translates to:
  /// **'Did not answer'**
  String get fleetUpdateUnreachable;

  /// No description provided for @fleetUpdateNothing.
  ///
  /// In en, this message translates to:
  /// **'Nothing to update'**
  String get fleetUpdateNothing;

  /// No description provided for @fleetUpdateNotChecked.
  ///
  /// In en, this message translates to:
  /// **'Ask the nodes what they are running, then decide'**
  String get fleetUpdateNotChecked;

  /// No description provided for @fleetUpdateUnreachableNote.
  ///
  /// In en, this message translates to:
  /// **'These were not reached, so they are not part of the update:'**
  String get fleetUpdateUnreachableNote;

  /// No description provided for @nodeAutoUpdate.
  ///
  /// In en, this message translates to:
  /// **'Keep this node updated'**
  String get nodeAutoUpdate;

  /// No description provided for @nodeAutoUpdateHint.
  ///
  /// In en, this message translates to:
  /// **'The server checks daily for a new veil release and installs it as root, unattended. Updating deliberately is recommended: this trusts whoever can publish a release, because the digest it verifies is published alongside the binary. It keeps the previous binary and restores it if the node does not come back.'**
  String get nodeAutoUpdateHint;

  /// No description provided for @nodeExitRefusesThisDevice.
  ///
  /// In en, this message translates to:
  /// **'This exit admits nobody yet: add this device\'s node id to proxy.exit.allowed_node_ids on the server, or it will refuse every stream once the node is updated.'**
  String get nodeExitRefusesThisDevice;

  /// No description provided for @nodeInstallUpdate.
  ///
  /// In en, this message translates to:
  /// **'Install or update software'**
  String get nodeInstallUpdate;

  /// No description provided for @nodeServices.
  ///
  /// In en, this message translates to:
  /// **'Services'**
  String get nodeServices;

  /// No description provided for @nodeAdvancedConfig.
  ///
  /// In en, this message translates to:
  /// **'Advanced configuration'**
  String get nodeAdvancedConfig;

  /// No description provided for @nodeServiceStatus.
  ///
  /// In en, this message translates to:
  /// **'Status'**
  String get nodeServiceStatus;

  /// No description provided for @nodeServiceStart.
  ///
  /// In en, this message translates to:
  /// **'Start'**
  String get nodeServiceStart;

  /// No description provided for @nodeServiceStop.
  ///
  /// In en, this message translates to:
  /// **'Stop'**
  String get nodeServiceStop;

  /// No description provided for @nodeServiceRestart.
  ///
  /// In en, this message translates to:
  /// **'Restart'**
  String get nodeServiceRestart;

  /// No description provided for @nodeServiceEnable.
  ///
  /// In en, this message translates to:
  /// **'Enable and start'**
  String get nodeServiceEnable;

  /// No description provided for @nodeServiceDisable.
  ///
  /// In en, this message translates to:
  /// **'Stop and disable'**
  String get nodeServiceDisable;

  /// No description provided for @nodeConfigLoad.
  ///
  /// In en, this message translates to:
  /// **'Load from server'**
  String get nodeConfigLoad;

  /// No description provided for @nodeConfigApply.
  ///
  /// In en, this message translates to:
  /// **'Validate, apply and restart'**
  String get nodeConfigApply;

  /// No description provided for @exitAdmissionTitle.
  ///
  /// In en, this message translates to:
  /// **'Who may exit through this node'**
  String get exitAdmissionTitle;

  /// No description provided for @exitAdmissionNobody.
  ///
  /// In en, this message translates to:
  /// **'Nobody. The exit is on and the list is empty, so it refuses every stream.'**
  String get exitAdmissionNobody;

  /// No description provided for @exitAdmissionOpen.
  ///
  /// In en, this message translates to:
  /// **'Open exit — any node may use it'**
  String get exitAdmissionOpen;

  /// No description provided for @exitAdmissionAddHint.
  ///
  /// In en, this message translates to:
  /// **'node id (64 hex)'**
  String get exitAdmissionAddHint;

  /// No description provided for @exitAdmissionAdd.
  ///
  /// In en, this message translates to:
  /// **'Admit'**
  String get exitAdmissionAdd;

  /// No description provided for @exitAdmissionInvalid.
  ///
  /// In en, this message translates to:
  /// **'A node id is 64 hexadecimal characters'**
  String get exitAdmissionInvalid;

  /// No description provided for @exitAdmissionUnsaved.
  ///
  /// In en, this message translates to:
  /// **'Edited here. Press Apply to send it to the server.'**
  String get exitAdmissionUnsaved;

  /// No description provided for @exitAdmissionUnreadable.
  ///
  /// In en, this message translates to:
  /// **'The config could not be read here: the exit list is spread over several lines, or the table appears twice. Edit it in the text below.'**
  String get exitAdmissionUnreadable;

  /// No description provided for @nodeConfigNotLoaded.
  ///
  /// In en, this message translates to:
  /// **'Load the current server config before editing it.'**
  String get nodeConfigNotLoaded;

  /// No description provided for @nodeUninstallSoftware.
  ///
  /// In en, this message translates to:
  /// **'Uninstall software (keep data)'**
  String get nodeUninstallSoftware;

  /// No description provided for @nodeDebootstrap.
  ///
  /// In en, this message translates to:
  /// **'Debootstrap node (erase everything)'**
  String get nodeDebootstrap;

  /// No description provided for @nodeDebootstrapConfirm.
  ///
  /// In en, this message translates to:
  /// **'This permanently deletes the remote node identity, state, configs and all veil/ogate/oproxy software. Type DELETE to continue.'**
  String get nodeDebootstrapConfirm;

  /// No description provided for @nodeDebootstrapType.
  ///
  /// In en, this message translates to:
  /// **'Type DELETE'**
  String get nodeDebootstrapType;

  /// No description provided for @nodeOperationOutput.
  ///
  /// In en, this message translates to:
  /// **'Server output'**
  String get nodeOperationOutput;

  /// No description provided for @nodeOperationRun.
  ///
  /// In en, this message translates to:
  /// **'Run command'**
  String get nodeOperationRun;

  /// No description provided for @nodeSelectServices.
  ///
  /// In en, this message translates to:
  /// **'Select services'**
  String get nodeSelectServices;

  /// No description provided for @provisionTitle.
  ///
  /// In en, this message translates to:
  /// **'Provision over SSH'**
  String get provisionTitle;

  /// No description provided for @provisionReleaseSection.
  ///
  /// In en, this message translates to:
  /// **'veil-cli release'**
  String get provisionReleaseSection;

  /// No description provided for @provisionReleaseTarget.
  ///
  /// In en, this message translates to:
  /// **'Server architecture'**
  String get provisionReleaseTarget;

  /// No description provided for @provisionReleaseTargetX64.
  ///
  /// In en, this message translates to:
  /// **'x86_64 Linux (portable musl)'**
  String get provisionReleaseTargetX64;

  /// No description provided for @provisionReleaseTargetArm64.
  ///
  /// In en, this message translates to:
  /// **'ARM64 Linux (portable musl)'**
  String get provisionReleaseTargetArm64;

  /// No description provided for @provisionReleaseRefresh.
  ///
  /// In en, this message translates to:
  /// **'Refresh GitHub fields'**
  String get provisionReleaseRefresh;

  /// No description provided for @provisionSourceGithub.
  ///
  /// In en, this message translates to:
  /// **'GitHub release'**
  String get provisionSourceGithub;

  /// No description provided for @provisionSourceCustom.
  ///
  /// In en, this message translates to:
  /// **'Custom link'**
  String get provisionSourceCustom;

  /// No description provided for @provisionReleaseLoading.
  ///
  /// In en, this message translates to:
  /// **'Loading the latest release from GitHub…'**
  String get provisionReleaseLoading;

  /// No description provided for @provisionReleaseLoaded.
  ///
  /// In en, this message translates to:
  /// **'Loaded GitHub release {tag}'**
  String provisionReleaseLoaded(String tag);

  /// No description provided for @provisionReleaseError.
  ///
  /// In en, this message translates to:
  /// **'Could not auto-fill from GitHub: {error}. You can enter both values manually.'**
  String provisionReleaseError(String error);

  /// No description provided for @provisionReleaseUrl.
  ///
  /// In en, this message translates to:
  /// **'veil-cli release URL'**
  String get provisionReleaseUrl;

  /// No description provided for @provisionReleaseHint.
  ///
  /// In en, this message translates to:
  /// **'Filled automatically from the official veilnetwork/veil GitHub release. Choose Custom link to override it.'**
  String get provisionReleaseHint;

  /// No description provided for @provisionCustomReleaseHint.
  ///
  /// In en, this message translates to:
  /// **'Enter a direct HTTPS link to your binary. You must also supply its SHA-256 below.'**
  String get provisionCustomReleaseHint;

  /// No description provided for @provisionSha256.
  ///
  /// In en, this message translates to:
  /// **'veil-cli SHA-256'**
  String get provisionSha256;

  /// No description provided for @provisionSha256Hint.
  ///
  /// In en, this message translates to:
  /// **'Required. The 64-hex SHA-256 published with that binary. Installation aborts on the server if the download does not match — this is what stops a tampered binary from running as root.'**
  String get provisionSha256Hint;

  /// No description provided for @provisionRunExit.
  ///
  /// In en, this message translates to:
  /// **'Run as an exit (route my traffic through it)'**
  String get provisionRunExit;

  /// No description provided for @provisionComponents.
  ///
  /// In en, this message translates to:
  /// **'Components'**
  String get provisionComponents;

  /// No description provided for @provisionTransports.
  ///
  /// In en, this message translates to:
  /// **'Incoming transports'**
  String get provisionTransports;

  /// No description provided for @provisionTransportObfs4TcpHint.
  ///
  /// In en, this message translates to:
  /// **'Obfuscated TCP listener for censorship-resistant peer connections.'**
  String get provisionTransportObfs4TcpHint;

  /// No description provided for @provisionTransportTcpHint.
  ///
  /// In en, this message translates to:
  /// **'Plain TCP listener without transport encryption.'**
  String get provisionTransportTcpHint;

  /// No description provided for @provisionTransportTlsHint.
  ///
  /// In en, this message translates to:
  /// **'TCP listener protected by the shared TLS certificate below.'**
  String get provisionTransportTlsHint;

  /// No description provided for @provisionTransportQuicHint.
  ///
  /// In en, this message translates to:
  /// **'QUIC listener over UDP, protected by the shared TLS certificate below.'**
  String get provisionTransportQuicHint;

  /// No description provided for @provisionTransportWsHint.
  ///
  /// In en, this message translates to:
  /// **'Plain WebSocket. No certificate, so it survives an HTTP proxy but not an observer — put it behind a TLS front, or prefer wss.'**
  String get provisionTransportWsHint;

  /// No description provided for @provisionTransportWssHint.
  ///
  /// In en, this message translates to:
  /// **'Secure WebSocket listener, protected by the shared TLS certificate below.'**
  String get provisionTransportWssHint;

  /// No description provided for @provisionTransportPort.
  ///
  /// In en, this message translates to:
  /// **'{transport} port'**
  String provisionTransportPort(String transport);

  /// No description provided for @provisionTransportNetwork.
  ///
  /// In en, this message translates to:
  /// **'Network protocol: {protocol}'**
  String provisionTransportNetwork(String protocol);

  /// No description provided for @provisionTransportCommon.
  ///
  /// In en, this message translates to:
  /// **'Shared transport settings'**
  String get provisionTransportCommon;

  /// No description provided for @provisionTransportCommonHint.
  ///
  /// In en, this message translates to:
  /// **'These values apply to every selected incoming transport.'**
  String get provisionTransportCommonHint;

  /// No description provided for @provisionAdvertiseHost.
  ///
  /// In en, this message translates to:
  /// **'Public host / IP (optional)'**
  String get provisionAdvertiseHost;

  /// No description provided for @provisionAdvertiseHostHint.
  ///
  /// In en, this message translates to:
  /// **'The same public address is advertised for every selected transport; each one keeps its own port.'**
  String get provisionAdvertiseHostHint;

  /// No description provided for @provisionTlsShared.
  ///
  /// In en, this message translates to:
  /// **'TLS certificate'**
  String get provisionTlsShared;

  /// No description provided for @provisionTlsSharedHint.
  ///
  /// In en, this message translates to:
  /// **'Used by: {transports}. Choose how the certificate is supplied to every selected TLS transport.'**
  String provisionTlsSharedHint(String transports);

  /// No description provided for @provisionTlsMode.
  ///
  /// In en, this message translates to:
  /// **'Certificate source'**
  String get provisionTlsMode;

  /// No description provided for @provisionTlsModeExisting.
  ///
  /// In en, this message translates to:
  /// **'Existing files'**
  String get provisionTlsModeExisting;

  /// No description provided for @provisionTlsModeAutomatic.
  ///
  /// In en, this message translates to:
  /// **'Automatic'**
  String get provisionTlsModeAutomatic;

  /// No description provided for @provisionTlsModeSelfSigned.
  ///
  /// In en, this message translates to:
  /// **'Self-signed'**
  String get provisionTlsModeSelfSigned;

  /// No description provided for @provisionTlsAutomaticName.
  ///
  /// In en, this message translates to:
  /// **'Domain or IP (optional override)'**
  String get provisionTlsAutomaticName;

  /// No description provided for @provisionTlsAutomaticNameHint.
  ///
  /// In en, this message translates to:
  /// **'Leave empty to use the public host / IP above. A DNS name gets Let\'s Encrypt; an IP gets a self-signed certificate with an IP SAN.'**
  String get provisionTlsAutomaticNameHint;

  /// No description provided for @provisionTlsLetsEncryptHint.
  ///
  /// In en, this message translates to:
  /// **'Let\'s Encrypt will be requested on the server. The domain must point to this server and inbound TCP port 80 must be open. Renewal is configured automatically.'**
  String get provisionTlsLetsEncryptHint;

  /// No description provided for @provisionTlsIpHint.
  ///
  /// In en, this message translates to:
  /// **'An IP address cannot use the standard Let\'s Encrypt flow here. A self-signed certificate with this IP in its SAN will be generated on the server.'**
  String get provisionTlsIpHint;

  /// No description provided for @provisionTlsUnknownHint.
  ///
  /// In en, this message translates to:
  /// **'Enter a domain or IP here, or set the public host / IP above.'**
  String get provisionTlsUnknownHint;

  /// No description provided for @provisionTlsEmail.
  ///
  /// In en, this message translates to:
  /// **'Let\'s Encrypt account email'**
  String get provisionTlsEmail;

  /// No description provided for @provisionTlsAgreeTerms.
  ///
  /// In en, this message translates to:
  /// **'I agree to the Let\'s Encrypt terms of service'**
  String get provisionTlsAgreeTerms;

  /// No description provided for @provisionTlsSelfSignedName.
  ///
  /// In en, this message translates to:
  /// **'Domain or IP in the certificate'**
  String get provisionTlsSelfSignedName;

  /// No description provided for @provisionTlsSelfSignedNameHint.
  ///
  /// In en, this message translates to:
  /// **'The value is written into the certificate\'s DNS or IP subject alternative name.'**
  String get provisionTlsSelfSignedNameHint;

  /// No description provided for @provisionTlsSelfSignedDays.
  ///
  /// In en, this message translates to:
  /// **'Validity in days (1–3650)'**
  String get provisionTlsSelfSignedDays;

  /// No description provided for @provisionTlsSelfSignedHint.
  ///
  /// In en, this message translates to:
  /// **'Clients must trust this self-signed certificate explicitly. Its private key is generated and kept on the server.'**
  String get provisionTlsSelfSignedHint;

  /// No description provided for @provisionTlsCert.
  ///
  /// In en, this message translates to:
  /// **'Remote TLS certificate path'**
  String get provisionTlsCert;

  /// No description provided for @provisionTlsKey.
  ///
  /// In en, this message translates to:
  /// **'Remote TLS private-key path'**
  String get provisionTlsKey;

  /// No description provided for @provisionTlsCa.
  ///
  /// In en, this message translates to:
  /// **'Remote TLS CA path (optional)'**
  String get provisionTlsCa;

  /// No description provided for @provisionComponentUrl.
  ///
  /// In en, this message translates to:
  /// **'{component} release URL'**
  String provisionComponentUrl(String component);

  /// No description provided for @provisionComponentSha.
  ///
  /// In en, this message translates to:
  /// **'{component} SHA-256'**
  String provisionComponentSha(String component);

  /// No description provided for @provisionScriptLabel.
  ///
  /// In en, this message translates to:
  /// **'Runs on the server as root — review before running:'**
  String get provisionScriptLabel;

  /// No description provided for @provisionPskMissing.
  ///
  /// In en, this message translates to:
  /// **'Deployment PSK isn\'t bundled in this build, so the node can\'t join the network. Provisioning is unavailable.'**
  String get provisionPskMissing;

  /// No description provided for @provisionRun.
  ///
  /// In en, this message translates to:
  /// **'Run over SSH'**
  String get provisionRun;

  /// No description provided for @provisionRunning.
  ///
  /// In en, this message translates to:
  /// **'Provisioning… (mining the identity can take a while)'**
  String get provisionRunning;

  /// No description provided for @provisionNeedUrl.
  ///
  /// In en, this message translates to:
  /// **'Enter an https release URL'**
  String get provisionNeedUrl;

  /// No description provided for @provisionInvalidConfig.
  ///
  /// In en, this message translates to:
  /// **'Check the required release, transport, port, and TLS fields'**
  String get provisionInvalidConfig;

  /// No description provided for @provisionAddedPeer.
  ///
  /// In en, this message translates to:
  /// **'Added the server to the peer list'**
  String get provisionAddedPeer;

  /// No description provided for @provisionPeerFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not add the server as a peer: {reason}'**
  String provisionPeerFailed(String reason);

  /// No description provided for @provisionAddedProxy.
  ///
  /// In en, this message translates to:
  /// **'Added the oproxy exit to the proxy list'**
  String get provisionAddedProxy;

  /// No description provided for @provisionProxyNeedsNodeId.
  ///
  /// In en, this message translates to:
  /// **'oproxy installed, but the server reported no node id — cannot add it to the proxy list'**
  String get provisionProxyNeedsNodeId;

  /// No description provided for @provisionSavedNodeId.
  ///
  /// In en, this message translates to:
  /// **'Saved the node id reported by the server'**
  String get provisionSavedNodeId;

  /// No description provided for @nodeSshConnect.
  ///
  /// In en, this message translates to:
  /// **'Connect over SSH'**
  String get nodeSshConnect;

  /// No description provided for @sshDialogTitle.
  ///
  /// In en, this message translates to:
  /// **'SSH to {host}'**
  String sshDialogTitle(String host);

  /// No description provided for @sshUsePassword.
  ///
  /// In en, this message translates to:
  /// **'Password'**
  String get sshUsePassword;

  /// No description provided for @sshUseKey.
  ///
  /// In en, this message translates to:
  /// **'Private key'**
  String get sshUseKey;

  /// No description provided for @sshPasswordLabel.
  ///
  /// In en, this message translates to:
  /// **'Password'**
  String get sshPasswordLabel;

  /// No description provided for @sshRemoteConfigEmpty.
  ///
  /// In en, this message translates to:
  /// **'The server returned no readable config.'**
  String get sshRemoteConfigEmpty;

  /// No description provided for @sshKeyLabel.
  ///
  /// In en, this message translates to:
  /// **'Private key (PEM)'**
  String get sshKeyLabel;

  /// No description provided for @sshKeyPassphraseLabel.
  ///
  /// In en, this message translates to:
  /// **'Key passphrase (optional)'**
  String get sshKeyPassphraseLabel;

  /// No description provided for @sshCredsNotSaved.
  ///
  /// In en, this message translates to:
  /// **'Credentials entered here are used once. Manage saved credentials in the node card.'**
  String get sshCredsNotSaved;

  /// No description provided for @sshCredentialsTitle.
  ///
  /// In en, this message translates to:
  /// **'SSH authentication'**
  String get sshCredentialsTitle;

  /// No description provided for @sshSavedPasswordLabel.
  ///
  /// In en, this message translates to:
  /// **'Saved SSH password (optional)'**
  String get sshSavedPasswordLabel;

  /// No description provided for @sshSavedPasswordHint.
  ///
  /// In en, this message translates to:
  /// **'Leave empty to remove the saved password.'**
  String get sshSavedPasswordHint;

  /// No description provided for @sshCredentialsEncryptedHint.
  ///
  /// In en, this message translates to:
  /// **'The password and private key are stored only inside xVeil\'s encrypted container.'**
  String get sshCredentialsEncryptedHint;

  /// No description provided for @sshCredentialsEndpointCleared.
  ///
  /// In en, this message translates to:
  /// **'The SSH endpoint changed, so the saved password and key were cleared for safety.'**
  String get sshCredentialsEndpointCleared;

  /// No description provided for @sshGenerateEd25519.
  ///
  /// In en, this message translates to:
  /// **'Generate an Ed25519 key'**
  String get sshGenerateEd25519;

  /// No description provided for @sshRegenerateEd25519.
  ///
  /// In en, this message translates to:
  /// **'Generate a new Ed25519 key'**
  String get sshRegenerateEd25519;

  /// No description provided for @sshSavedEd25519Title.
  ///
  /// In en, this message translates to:
  /// **'Saved Ed25519 key'**
  String get sshSavedEd25519Title;

  /// No description provided for @sshPublicKeyLabel.
  ///
  /// In en, this message translates to:
  /// **'Add this line to ~/.ssh/authorized_keys on the server:'**
  String get sshPublicKeyLabel;

  /// No description provided for @sshCopyPublicKey.
  ///
  /// In en, this message translates to:
  /// **'Copy public key'**
  String get sshCopyPublicKey;

  /// No description provided for @sshPublicKeyCopied.
  ///
  /// In en, this message translates to:
  /// **'Public key copied'**
  String get sshPublicKeyCopied;

  /// No description provided for @sshRemoveSavedKey.
  ///
  /// In en, this message translates to:
  /// **'Remove saved key'**
  String get sshRemoveSavedKey;

  /// No description provided for @sshUseSavedKeyHint.
  ///
  /// In en, this message translates to:
  /// **'Leave empty to use the saved Ed25519 key.'**
  String get sshUseSavedKeyHint;

  /// No description provided for @sshOtherKeyLabel.
  ///
  /// In en, this message translates to:
  /// **'Another private key (PEM, this time only)'**
  String get sshOtherKeyLabel;

  /// No description provided for @sshCredentialRequired.
  ///
  /// In en, this message translates to:
  /// **'Enter a password or private key'**
  String get sshCredentialRequired;

  /// No description provided for @sshCredentialsSaving.
  ///
  /// In en, this message translates to:
  /// **'Saving…'**
  String get sshCredentialsSaving;

  /// No description provided for @sshCredentialsSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not save SSH credentials: {error}'**
  String sshCredentialsSaveFailed(String error);

  /// Shown when the node registry could not be committed to encrypted storage; the change is not saved.
  ///
  /// In en, this message translates to:
  /// **'The node list could not be saved: {error}'**
  String nodeRegistrySaveFailed(String error);

  /// No description provided for @nodeHostKeyNotRemembered.
  ///
  /// In en, this message translates to:
  /// **'The host key could not be saved: {error}. The next connection will ask you to confirm it again.'**
  String nodeHostKeyNotRemembered(String error);

  /// No description provided for @nodeRemoteChangedLocalNot.
  ///
  /// In en, this message translates to:
  /// **'The server was changed, but this app could not record it: {error}'**
  String nodeRemoteChangedLocalNot(String error);

  /// No description provided for @sshKeyGenerationFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not generate the key: {error}'**
  String sshKeyGenerationFailed(String error);

  /// No description provided for @sshConnectRun.
  ///
  /// In en, this message translates to:
  /// **'Connect & check'**
  String get sshConnectRun;

  /// No description provided for @sshConnecting.
  ///
  /// In en, this message translates to:
  /// **'Connecting…'**
  String get sshConnecting;

  /// No description provided for @sshDone.
  ///
  /// In en, this message translates to:
  /// **'Done (exit {code})'**
  String sshDone(String code);

  /// No description provided for @sshError.
  ///
  /// In en, this message translates to:
  /// **'Failed: {err}'**
  String sshError(String err);

  /// No description provided for @nodeCheckReachable.
  ///
  /// In en, this message translates to:
  /// **'Check reachability'**
  String get nodeCheckReachable;

  /// No description provided for @nodeChecking.
  ///
  /// In en, this message translates to:
  /// **'Checking…'**
  String get nodeChecking;

  /// No description provided for @nodeReachable.
  ///
  /// In en, this message translates to:
  /// **'Reachable'**
  String get nodeReachable;

  /// No description provided for @nodeUnreachable.
  ///
  /// In en, this message translates to:
  /// **'Unreachable'**
  String get nodeUnreachable;

  /// No description provided for @networkExtTitle.
  ///
  /// In en, this message translates to:
  /// **'Extensions (Lua)'**
  String get networkExtTitle;

  /// No description provided for @networkExtSub.
  ///
  /// In en, this message translates to:
  /// **'Load sandboxed add-ons'**
  String get networkExtSub;

  /// No description provided for @networkComingLater.
  ///
  /// In en, this message translates to:
  /// **'Coming in a later milestone'**
  String get networkComingLater;

  /// No description provided for @networkFileLimit.
  ///
  /// In en, this message translates to:
  /// **'The node could not start. xVeil reached its limit for open files and connections. Quit the app completely and reopen it.'**
  String get networkFileLimit;

  /// No description provided for @networkStatusError.
  ///
  /// In en, this message translates to:
  /// **'Error'**
  String get networkStatusError;

  /// No description provided for @networkBackgroundTitle.
  ///
  /// In en, this message translates to:
  /// **'Keep running in background'**
  String get networkBackgroundTitle;

  /// No description provided for @networkBackgroundHint.
  ///
  /// In en, this message translates to:
  /// **'Android only. Keep the node, proxy, and message delivery running when the window is closed. Your session stays in memory and xVeil checks sign-in when you reopen it. Android shows a persistent notification and battery use may increase.'**
  String get networkBackgroundHint;

  /// No description provided for @networkBackgroundAllowTitle.
  ///
  /// In en, this message translates to:
  /// **'Allow background work'**
  String get networkBackgroundAllowTitle;

  /// No description provided for @networkBackgroundAllowBody.
  ///
  /// In en, this message translates to:
  /// **'For messages to arrive while xVeil is in the background, allow it to run without battery restrictions. On some phones (e.g. Xiaomi, Samsung) you must ALSO enable “Autostart” / remove battery limits in the app\'s settings.'**
  String get networkBackgroundAllowBody;

  /// No description provided for @networkBackgroundAllowGrant.
  ///
  /// In en, this message translates to:
  /// **'Allow'**
  String get networkBackgroundAllowGrant;

  /// No description provided for @networkBackgroundOpenSettings.
  ///
  /// In en, this message translates to:
  /// **'App settings'**
  String get networkBackgroundOpenSettings;

  /// No description provided for @callBatteryAllowTitle.
  ///
  /// In en, this message translates to:
  /// **'Keep calls alive in the background?'**
  String get callBatteryAllowTitle;

  /// No description provided for @callBatteryAllowBody.
  ///
  /// In en, this message translates to:
  /// **'Some phones stop a call when you switch away from xVeil. Allow it to ignore battery optimization so backgrounded calls keep running.'**
  String get callBatteryAllowBody;

  /// No description provided for @networkBackgroundLater.
  ///
  /// In en, this message translates to:
  /// **'Later'**
  String get networkBackgroundLater;

  /// No description provided for @peersTitle.
  ///
  /// In en, this message translates to:
  /// **'Connected peers'**
  String get peersTitle;

  /// No description provided for @peersSectionActive.
  ///
  /// In en, this message translates to:
  /// **'Active'**
  String get peersSectionActive;

  /// No description provided for @peersSectionInactive.
  ///
  /// In en, this message translates to:
  /// **'Inactive'**
  String get peersSectionInactive;

  /// No description provided for @peersEmpty.
  ///
  /// In en, this message translates to:
  /// **'No peers yet'**
  String get peersEmpty;

  /// No description provided for @peersEmptyHint.
  ///
  /// In en, this message translates to:
  /// **'When your node connects to others, they appear here.'**
  String get peersEmptyHint;

  /// No description provided for @peerActiveNow.
  ///
  /// In en, this message translates to:
  /// **'active now'**
  String get peerActiveNow;

  /// No description provided for @peerNeverSeen.
  ///
  /// In en, this message translates to:
  /// **'not yet connected'**
  String get peerNeverSeen;

  /// No description provided for @peerLastSeenLabel.
  ///
  /// In en, this message translates to:
  /// **'last active'**
  String get peerLastSeenLabel;

  /// No description provided for @peerDetailsTitle.
  ///
  /// In en, this message translates to:
  /// **'Peer details'**
  String get peerDetailsTitle;

  /// No description provided for @peerFieldNodeId.
  ///
  /// In en, this message translates to:
  /// **'node_id'**
  String get peerFieldNodeId;

  /// No description provided for @peerFieldTransport.
  ///
  /// In en, this message translates to:
  /// **'transport'**
  String get peerFieldTransport;

  /// No description provided for @peerFieldState.
  ///
  /// In en, this message translates to:
  /// **'state'**
  String get peerFieldState;

  /// No description provided for @peerFieldDirection.
  ///
  /// In en, this message translates to:
  /// **'direction'**
  String get peerFieldDirection;

  /// No description provided for @peerFieldLastSeen.
  ///
  /// In en, this message translates to:
  /// **'last active (seen by this device)'**
  String get peerFieldLastSeen;

  /// No description provided for @peerStateActive.
  ///
  /// In en, this message translates to:
  /// **'Active'**
  String get peerStateActive;

  /// No description provided for @peerStateConnecting.
  ///
  /// In en, this message translates to:
  /// **'Connecting'**
  String get peerStateConnecting;

  /// No description provided for @peerStateClosed.
  ///
  /// In en, this message translates to:
  /// **'Disconnected'**
  String get peerStateClosed;

  /// No description provided for @peerStateUnknown.
  ///
  /// In en, this message translates to:
  /// **'Unknown'**
  String get peerStateUnknown;

  /// No description provided for @peerDirInbound.
  ///
  /// In en, this message translates to:
  /// **'Inbound'**
  String get peerDirInbound;

  /// No description provided for @peerDirOutbound.
  ///
  /// In en, this message translates to:
  /// **'Outbound'**
  String get peerDirOutbound;

  /// No description provided for @peerDirUnknown.
  ///
  /// In en, this message translates to:
  /// **'Unknown'**
  String get peerDirUnknown;

  /// No description provided for @timeJustNow.
  ///
  /// In en, this message translates to:
  /// **'just now'**
  String get timeJustNow;

  /// No description provided for @timeMinutesAgo.
  ///
  /// In en, this message translates to:
  /// **'{n}m ago'**
  String timeMinutesAgo(int n);

  /// No description provided for @timeHoursAgo.
  ///
  /// In en, this message translates to:
  /// **'{n}h ago'**
  String timeHoursAgo(int n);

  /// No description provided for @timeDaysAgo.
  ///
  /// In en, this message translates to:
  /// **'{n}d ago'**
  String timeDaysAgo(int n);

  /// No description provided for @peersAddAction.
  ///
  /// In en, this message translates to:
  /// **'Add peer'**
  String get peersAddAction;

  /// No description provided for @peersAddTitle.
  ///
  /// In en, this message translates to:
  /// **'Add a peer by link'**
  String get peersAddTitle;

  /// No description provided for @peersAddHint.
  ///
  /// In en, this message translates to:
  /// **'Paste a veil:bootstrap link. A node produces its own with `veil-cli bootstrap invite`; a deployed server saves it here automatically.'**
  String get peersAddHint;

  /// No description provided for @peersAddFieldLabel.
  ///
  /// In en, this message translates to:
  /// **'Bootstrap link'**
  String get peersAddFieldLabel;

  /// No description provided for @peersAddPaste.
  ///
  /// In en, this message translates to:
  /// **'Paste'**
  String get peersAddPaste;

  /// No description provided for @peersAddInvalid.
  ///
  /// In en, this message translates to:
  /// **'Not a bootstrap link: {reason}'**
  String peersAddInvalid(String reason);

  /// No description provided for @peersAddNoTransport.
  ///
  /// In en, this message translates to:
  /// **'This link carries an identity but no address, so there is nothing to dial. Use it to add a contact instead.'**
  String get peersAddNoTransport;

  /// No description provided for @peersAddNoNode.
  ///
  /// In en, this message translates to:
  /// **'The node is not running yet'**
  String get peersAddNoNode;

  /// No description provided for @peersAddDone.
  ///
  /// In en, this message translates to:
  /// **'Peer added'**
  String get peersAddDone;

  /// No description provided for @peersAddFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not add the peer: {reason}'**
  String peersAddFailed(String reason);

  /// No description provided for @peersAddResolved.
  ///
  /// In en, this message translates to:
  /// **'node {nodeId}… via {transport}'**
  String peersAddResolved(String nodeId, String transport);

  /// No description provided for @peersShareAction.
  ///
  /// In en, this message translates to:
  /// **'Share entry nodes'**
  String get peersShareAction;

  /// No description provided for @peersShareTitle.
  ///
  /// In en, this message translates to:
  /// **'Share entry nodes'**
  String get peersShareTitle;

  /// No description provided for @peersShareSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Pick nodes to give a friend working entry points to the network — useful if the default seeds are blocked where they are. This shares ONLY these nodes, never your identity.'**
  String get peersShareSubtitle;

  /// No description provided for @peersShareNone.
  ///
  /// In en, this message translates to:
  /// **'No known entry nodes to share'**
  String get peersShareNone;

  /// No description provided for @peersShareSelectOne.
  ///
  /// In en, this message translates to:
  /// **'Select at least one node'**
  String get peersShareSelectOne;

  /// No description provided for @peersShareGenerate.
  ///
  /// In en, this message translates to:
  /// **'Generate link'**
  String get peersShareGenerate;

  /// No description provided for @peersShareScanHint.
  ///
  /// In en, this message translates to:
  /// **'Have your friend scan this or open the link in xVeil'**
  String get peersShareScanHint;

  /// No description provided for @peerActiveBadge.
  ///
  /// In en, this message translates to:
  /// **'active'**
  String get peerActiveBadge;

  /// No description provided for @peersImported.
  ///
  /// In en, this message translates to:
  /// **'Added {n} entry nodes'**
  String peersImported(int n);

  /// No description provided for @onboardRepeatPassword.
  ///
  /// In en, this message translates to:
  /// **'Repeat password'**
  String get onboardRepeatPassword;

  /// No description provided for @onboardPasswordTitle.
  ///
  /// In en, this message translates to:
  /// **'Set a password'**
  String get onboardPasswordTitle;

  /// No description provided for @onboardPasswordSubtitle.
  ///
  /// In en, this message translates to:
  /// **'This password unlocks your space on this device. There is no reset.'**
  String get onboardPasswordSubtitle;

  /// No description provided for @onboardPasswordTooShort.
  ///
  /// In en, this message translates to:
  /// **'Use at least 6 characters'**
  String get onboardPasswordTooShort;

  /// No description provided for @onboardPasswordMismatch.
  ///
  /// In en, this message translates to:
  /// **'Passwords do not match'**
  String get onboardPasswordMismatch;

  /// No description provided for @securityCenterTooltip.
  ///
  /// In en, this message translates to:
  /// **'Security'**
  String get securityCenterTooltip;

  /// No description provided for @securityCenterAnonymousOn.
  ///
  /// In en, this message translates to:
  /// **'This identity routes over onion'**
  String get securityCenterAnonymousOn;

  /// No description provided for @securityCenterAnonymousOff.
  ///
  /// In en, this message translates to:
  /// **'This identity does not route over onion'**
  String get securityCenterAnonymousOff;

  /// No description provided for @securityCenterTitle.
  ///
  /// In en, this message translates to:
  /// **'Security & network'**
  String get securityCenterTitle;

  /// No description provided for @callStartTooltip.
  ///
  /// In en, this message translates to:
  /// **'Call'**
  String get callStartTooltip;

  /// No description provided for @callAudio.
  ///
  /// In en, this message translates to:
  /// **'Audio call'**
  String get callAudio;

  /// No description provided for @callVideo.
  ///
  /// In en, this message translates to:
  /// **'Video call'**
  String get callVideo;

  /// No description provided for @callScreen.
  ///
  /// In en, this message translates to:
  /// **'Screen share'**
  String get callScreen;

  /// No description provided for @callIncoming.
  ///
  /// In en, this message translates to:
  /// **'Incoming call'**
  String get callIncoming;

  /// No description provided for @callDialing.
  ///
  /// In en, this message translates to:
  /// **'Calling…'**
  String get callDialing;

  /// No description provided for @callConnecting.
  ///
  /// In en, this message translates to:
  /// **'Connecting…'**
  String get callConnecting;

  /// No description provided for @callActive.
  ///
  /// In en, this message translates to:
  /// **'In call'**
  String get callActive;

  /// No description provided for @callAccept.
  ///
  /// In en, this message translates to:
  /// **'Accept'**
  String get callAccept;

  /// No description provided for @callDecline.
  ///
  /// In en, this message translates to:
  /// **'Decline'**
  String get callDecline;

  /// No description provided for @callEnd.
  ///
  /// In en, this message translates to:
  /// **'End call'**
  String get callEnd;

  /// No description provided for @callCancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get callCancel;

  /// No description provided for @callEnded.
  ///
  /// In en, this message translates to:
  /// **'Call ended'**
  String get callEnded;

  /// No description provided for @callMicOn.
  ///
  /// In en, this message translates to:
  /// **'Mic on'**
  String get callMicOn;

  /// No description provided for @callMicOff.
  ///
  /// In en, this message translates to:
  /// **'Mic off'**
  String get callMicOff;

  /// No description provided for @callPeerMicOff.
  ///
  /// In en, this message translates to:
  /// **'Muted their microphone'**
  String get callPeerMicOff;

  /// No description provided for @callCameraOn.
  ///
  /// In en, this message translates to:
  /// **'Camera on'**
  String get callCameraOn;

  /// No description provided for @callCameraOff.
  ///
  /// In en, this message translates to:
  /// **'Camera off'**
  String get callCameraOff;

  /// No description provided for @callDevices.
  ///
  /// In en, this message translates to:
  /// **'Devices'**
  String get callDevices;

  /// No description provided for @callSettingsAudio.
  ///
  /// In en, this message translates to:
  /// **'Audio'**
  String get callSettingsAudio;

  /// No description provided for @callSettingsVideo.
  ///
  /// In en, this message translates to:
  /// **'Video'**
  String get callSettingsVideo;

  /// No description provided for @callAudioOutput.
  ///
  /// In en, this message translates to:
  /// **'Audio output'**
  String get callAudioOutput;

  /// No description provided for @callSpeaker.
  ///
  /// In en, this message translates to:
  /// **'Speaker'**
  String get callSpeaker;

  /// No description provided for @callEarpiece.
  ///
  /// In en, this message translates to:
  /// **'Phone earpiece'**
  String get callEarpiece;

  /// No description provided for @callCameras.
  ///
  /// In en, this message translates to:
  /// **'Cameras'**
  String get callCameras;

  /// No description provided for @callSpeakers.
  ///
  /// In en, this message translates to:
  /// **'Output devices'**
  String get callSpeakers;

  /// No description provided for @callSystemAudioInput.
  ///
  /// In en, this message translates to:
  /// **'System microphone'**
  String get callSystemAudioInput;

  /// No description provided for @callSystemAudioOutput.
  ///
  /// In en, this message translates to:
  /// **'System output'**
  String get callSystemAudioOutput;

  /// No description provided for @callMicrophones.
  ///
  /// In en, this message translates to:
  /// **'Microphones'**
  String get callMicrophones;

  /// No description provided for @callDisplays.
  ///
  /// In en, this message translates to:
  /// **'Displays'**
  String get callDisplays;

  /// No description provided for @callWindows.
  ///
  /// In en, this message translates to:
  /// **'Windows'**
  String get callWindows;

  /// No description provided for @callNoAudioDevices.
  ///
  /// In en, this message translates to:
  /// **'No audio devices available'**
  String get callNoAudioDevices;

  /// No description provided for @callNoCaptureDevices.
  ///
  /// In en, this message translates to:
  /// **'No capture devices available'**
  String get callNoCaptureDevices;

  /// No description provided for @callDeviceSwitchFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not switch device'**
  String get callDeviceSwitchFailed;

  /// No description provided for @callConnectionFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not connect the call.'**
  String get callConnectionFailed;

  /// No description provided for @callSwitchCamera.
  ///
  /// In en, this message translates to:
  /// **'Switch camera'**
  String get callSwitchCamera;

  /// No description provided for @callScreenOn.
  ///
  /// In en, this message translates to:
  /// **'Sharing screen'**
  String get callScreenOn;

  /// No description provided for @callScreenOff.
  ///
  /// In en, this message translates to:
  /// **'Share screen'**
  String get callScreenOff;

  /// No description provided for @callScreenWaiting.
  ///
  /// In en, this message translates to:
  /// **'Waiting for shared screen…'**
  String get callScreenWaiting;

  /// No description provided for @callScreenPermissionRequired.
  ///
  /// In en, this message translates to:
  /// **'Allow Screen Recording for xveil in System Settings, then try again'**
  String get callScreenPermissionRequired;

  /// No description provided for @callOpenScreenSettings.
  ///
  /// In en, this message translates to:
  /// **'Open Settings'**
  String get callOpenScreenSettings;

  /// No description provided for @groupCallOngoing.
  ///
  /// In en, this message translates to:
  /// **'Group call in progress'**
  String get groupCallOngoing;

  /// No description provided for @groupCallJoinAction.
  ///
  /// In en, this message translates to:
  /// **'Join'**
  String get groupCallJoinAction;

  /// No description provided for @callVideoPaused.
  ///
  /// In en, this message translates to:
  /// **'Video paused'**
  String get callVideoPaused;

  /// No description provided for @callVideoWaiting.
  ///
  /// In en, this message translates to:
  /// **'Waiting for video…'**
  String get callVideoWaiting;

  /// No description provided for @callPathOnion.
  ///
  /// In en, this message translates to:
  /// **'Anonymous (onion)'**
  String get callPathOnion;

  /// No description provided for @callPathRelay.
  ///
  /// In en, this message translates to:
  /// **'Relayed'**
  String get callPathRelay;

  /// No description provided for @callPathP2P.
  ///
  /// In en, this message translates to:
  /// **'Direct (P2P)'**
  String get callPathP2P;

  /// No description provided for @callPathNoDirectSession.
  ///
  /// In en, this message translates to:
  /// **'no direct link'**
  String get callPathNoDirectSession;

  /// No description provided for @groupCallTitle.
  ///
  /// In en, this message translates to:
  /// **'Group call'**
  String get groupCallTitle;

  /// No description provided for @groupCallIncoming.
  ///
  /// In en, this message translates to:
  /// **'Incoming group call'**
  String get groupCallIncoming;

  /// No description provided for @groupCallPlatformUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Group calls and voice channels are unavailable on this platform.'**
  String get groupCallPlatformUnavailable;

  /// No description provided for @groupCallStartAudio.
  ///
  /// In en, this message translates to:
  /// **'Start group audio call'**
  String get groupCallStartAudio;

  /// No description provided for @groupCallConnectionFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not connect to the group call.'**
  String get groupCallConnectionFailed;

  /// No description provided for @groupCallStartVideo.
  ///
  /// In en, this message translates to:
  /// **'Start group video call'**
  String get groupCallStartVideo;

  /// No description provided for @callRequireP2P.
  ///
  /// In en, this message translates to:
  /// **'Allow P2P for this contact in chat settings.'**
  String get callRequireP2P;

  /// No description provided for @callLocalBusy.
  ///
  /// In en, this message translates to:
  /// **'Another call is already active'**
  String get callLocalBusy;

  /// No description provided for @callMediaStopping.
  ///
  /// In en, this message translates to:
  /// **'xVeil is still releasing the microphone and camera from the previous call. Try again in a few seconds.'**
  String get callMediaStopping;

  /// No description provided for @groupCallLeave.
  ///
  /// In en, this message translates to:
  /// **'Leave call'**
  String get groupCallLeave;

  /// No description provided for @groupCallEndEveryone.
  ///
  /// In en, this message translates to:
  /// **'End for everyone'**
  String get groupCallEndEveryone;

  /// No description provided for @groupCallMinimize.
  ///
  /// In en, this message translates to:
  /// **'Minimize group call'**
  String get groupCallMinimize;

  /// No description provided for @groupCallExpand.
  ///
  /// In en, this message translates to:
  /// **'Open group call'**
  String get groupCallExpand;

  /// No description provided for @settingsNickname.
  ///
  /// In en, this message translates to:
  /// **'Nickname'**
  String get settingsNickname;

  /// No description provided for @settingsNicknameHint.
  ///
  /// In en, this message translates to:
  /// **'Claim an @name others can find you by'**
  String get settingsNicknameHint;

  /// No description provided for @videoPlayError.
  ///
  /// In en, this message translates to:
  /// **'Could not play this video'**
  String get videoPlayError;

  /// No description provided for @videoPlayUnsupported.
  ///
  /// In en, this message translates to:
  /// **'The built-in decoder cannot play this format. On Linux, system GStreamer codecs can enable additional formats.'**
  String get videoPlayUnsupported;

  /// No description provided for @emojiSearchHint.
  ///
  /// In en, this message translates to:
  /// **'Search emoji'**
  String get emojiSearchHint;

  /// No description provided for @chatEmojiTooltip.
  ///
  /// In en, this message translates to:
  /// **'Emoji'**
  String get chatEmojiTooltip;

  /// No description provided for @chatMoreActions.
  ///
  /// In en, this message translates to:
  /// **'More actions'**
  String get chatMoreActions;

  /// No description provided for @composerCamera.
  ///
  /// In en, this message translates to:
  /// **'Camera'**
  String get composerCamera;

  /// No description provided for @composerUploadPhoto.
  ///
  /// In en, this message translates to:
  /// **'Upload photo'**
  String get composerUploadPhoto;

  /// No description provided for @composerUploadVideo.
  ///
  /// In en, this message translates to:
  /// **'Upload video'**
  String get composerUploadVideo;

  /// No description provided for @composerUploadFile.
  ///
  /// In en, this message translates to:
  /// **'Upload file'**
  String get composerUploadFile;

  /// No description provided for @composerPoll.
  ///
  /// In en, this message translates to:
  /// **'Poll'**
  String get composerPoll;

  /// No description provided for @composerLocation.
  ///
  /// In en, this message translates to:
  /// **'Location'**
  String get composerLocation;

  /// No description provided for @composerPlanned.
  ///
  /// In en, this message translates to:
  /// **'Planned'**
  String get composerPlanned;

  /// No description provided for @composerGif.
  ///
  /// In en, this message translates to:
  /// **'GIF'**
  String get composerGif;

  /// No description provided for @composerGifLocal.
  ///
  /// In en, this message translates to:
  /// **'Choose GIF from device'**
  String get composerGifLocal;

  /// No description provided for @composerGifPrivacy.
  ///
  /// In en, this message translates to:
  /// **'No external GIF search: your query never leaves xVeil.'**
  String get composerGifPrivacy;

  /// No description provided for @composerCameraUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Camera capture is unavailable on this device'**
  String get composerCameraUnavailable;

  /// No description provided for @nicknameTitle.
  ///
  /// In en, this message translates to:
  /// **'Nickname'**
  String get nicknameTitle;

  /// No description provided for @nicknameIntro.
  ///
  /// In en, this message translates to:
  /// **'A nickname is a public @name on the veil network that resolves to this identity. Claiming costs proof-of-work: short names cost much more. A name can be taken over by strictly more work, so you can reinforce yours anytime.'**
  String get nicknameIntro;

  /// No description provided for @nicknameFieldLabel.
  ///
  /// In en, this message translates to:
  /// **'Name (a–z, 0–9, _)'**
  String get nicknameFieldLabel;

  /// No description provided for @nicknameCheck.
  ///
  /// In en, this message translates to:
  /// **'Check availability'**
  String get nicknameCheck;

  /// No description provided for @nicknameFree.
  ///
  /// In en, this message translates to:
  /// **'Available'**
  String get nicknameFree;

  /// No description provided for @nicknameMineVerdict.
  ///
  /// In en, this message translates to:
  /// **'Already yours'**
  String get nicknameMineVerdict;

  /// No description provided for @nicknameTakenWeight.
  ///
  /// In en, this message translates to:
  /// **'Taken — protection weight {weight}'**
  String nicknameTakenWeight(String weight);

  /// No description provided for @nicknameClaim.
  ///
  /// In en, this message translates to:
  /// **'Claim name'**
  String get nicknameClaim;

  /// No description provided for @nicknameNoIdentityKeyHere.
  ///
  /// In en, this message translates to:
  /// **'This device has no copy of the identity key, so it cannot claim a name for it. Claim from the device that holds the identity, or bring its recovery certificate here first.'**
  String get nicknameNoIdentityKeyHere;

  /// No description provided for @nicknameMiningLabel.
  ///
  /// In en, this message translates to:
  /// **'Mining proof-of-work…'**
  String get nicknameMiningLabel;

  /// No description provided for @nicknameMiningStats.
  ///
  /// In en, this message translates to:
  /// **'weight {weight} / {target} · {hashes} hashes'**
  String nicknameMiningStats(String weight, String target, String hashes);

  /// No description provided for @nicknamePublishing.
  ///
  /// In en, this message translates to:
  /// **'Publishing…'**
  String get nicknamePublishing;

  /// No description provided for @nicknameWeightExplain.
  ///
  /// In en, this message translates to:
  /// **'Protection weight is the cumulative proof-of-work pinned to the name — the value shown is the live network weight. Taking the name over requires strictly more work; Reinforce raises that price.'**
  String get nicknameWeightExplain;

  /// No description provided for @nicknameOwnedTakenOver.
  ///
  /// In en, this message translates to:
  /// **'The name was taken over with heavier work (rival weight {weight}). Reinforce wins it back by mining strictly more.'**
  String nicknameOwnedTakenOver(String weight);

  /// No description provided for @nicknameOwnedWeight.
  ///
  /// In en, this message translates to:
  /// **'Protection weight {weight}'**
  String nicknameOwnedWeight(String weight);

  /// No description provided for @nicknameTopUp.
  ///
  /// In en, this message translates to:
  /// **'Reinforce (mine more)'**
  String get nicknameTopUp;

  /// No description provided for @nicknameClaimed.
  ///
  /// In en, this message translates to:
  /// **'Name published'**
  String get nicknameClaimed;

  /// No description provided for @nicknameNotFound.
  ///
  /// In en, this message translates to:
  /// **'Name not found on the network'**
  String get nicknameNotFound;

  /// No description provided for @nicknameIsSelf.
  ///
  /// In en, this message translates to:
  /// **'That name points to you'**
  String get nicknameIsSelf;

  /// No description provided for @nicknameOwnerChanged.
  ///
  /// In en, this message translates to:
  /// **'This name has changed owners on the network. The contact still points to the person you added.'**
  String get nicknameOwnerChanged;

  /// No description provided for @settingsDevices.
  ///
  /// In en, this message translates to:
  /// **'My devices'**
  String get settingsDevices;

  /// No description provided for @settingsDevicesHint.
  ///
  /// In en, this message translates to:
  /// **'Link, review, or revoke devices that share this identity'**
  String get settingsDevicesHint;

  /// No description provided for @devicesThisDevice.
  ///
  /// In en, this message translates to:
  /// **'This device'**
  String get devicesThisDevice;

  /// No description provided for @devicesNoGroup.
  ///
  /// In en, this message translates to:
  /// **'No other devices are linked yet'**
  String get devicesNoGroup;

  /// No description provided for @devicesLinkNew.
  ///
  /// In en, this message translates to:
  /// **'Link a new device'**
  String get devicesLinkNew;

  /// No description provided for @devicesJoinExisting.
  ///
  /// In en, this message translates to:
  /// **'Join an existing device'**
  String get devicesJoinExisting;

  /// No description provided for @devicesPairQrHint.
  ///
  /// In en, this message translates to:
  /// **'Select Scan on the new device.\nScan this QR code or paste the pairing code.'**
  String get devicesPairQrHint;

  /// No description provided for @devicesPairLanUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Code unavailable. Reopen this screen or select Scan.'**
  String get devicesPairLanUnavailable;

  /// No description provided for @devicesPairCannotReach.
  ///
  /// In en, this message translates to:
  /// **'Device unreachable. Check Veil or local network connectivity and scan the QR code again.'**
  String get devicesPairCannotReach;

  /// No description provided for @devicesPairQrExpires.
  ///
  /// In en, this message translates to:
  /// **'This code expires in 10 minutes. Reopen this screen if it expires.'**
  String get devicesPairQrExpires;

  /// No description provided for @devicesPairRequest.
  ///
  /// In en, this message translates to:
  /// **'Phone {device} requests access. Comparison code: {code}'**
  String devicesPairRequest(String device, String code);

  /// No description provided for @devicesPairCompare.
  ///
  /// In en, this message translates to:
  /// **'Compare the codes on both devices. If they match, approve the link.'**
  String get devicesPairCompare;

  /// No description provided for @devicesPairCodesMatch.
  ///
  /// In en, this message translates to:
  /// **'The codes on both devices match'**
  String get devicesPairCodesMatch;

  /// No description provided for @devicesPairTabShow.
  ///
  /// In en, this message translates to:
  /// **'Show QR'**
  String get devicesPairTabShow;

  /// No description provided for @devicesPairTabScan.
  ///
  /// In en, this message translates to:
  /// **'Scan'**
  String get devicesPairTabScan;

  /// No description provided for @devicesPairReplyHint.
  ///
  /// In en, this message translates to:
  /// **'After approval, scan the QR code returned by the other device or paste its code below.'**
  String get devicesPairReplyHint;

  /// No description provided for @devicesPairReplyScan.
  ///
  /// In en, this message translates to:
  /// **'Scan reply QR code'**
  String get devicesPairReplyScan;

  /// No description provided for @devicesPairSending.
  ///
  /// In en, this message translates to:
  /// **'Approval complete. Waiting for the phone to receive setup, then encrypted history will be sent.'**
  String get devicesPairSending;

  /// No description provided for @devicesPairManualFallback.
  ///
  /// In en, this message translates to:
  /// **'If the phone did not receive setup'**
  String get devicesPairManualFallback;

  /// No description provided for @devicesPairScanHint.
  ///
  /// In en, this message translates to:
  /// **'On your other device open\nMy devices → Link new device.\nScan the QR code or paste the pairing code.'**
  String get devicesPairScanHint;

  /// No description provided for @devicesPairScan.
  ///
  /// In en, this message translates to:
  /// **'Scan device QR code'**
  String get devicesPairScan;

  /// No description provided for @devicesPairWait.
  ///
  /// In en, this message translates to:
  /// **'Comparison code: {code}. Compare it on both devices and approve on the other device.'**
  String devicesPairWait(String code);

  /// No description provided for @devicesPhrase.
  ///
  /// In en, this message translates to:
  /// **'Recovery phrase'**
  String get devicesPhrase;

  /// No description provided for @devicesPhraseHint.
  ///
  /// In en, this message translates to:
  /// **'The phrase decrypts the sovereign key for this one action. It is not stored.'**
  String get devicesPhraseHint;

  /// No description provided for @devicesRecoveryCode.
  ///
  /// In en, this message translates to:
  /// **'Recovery code'**
  String get devicesRecoveryCode;

  /// No description provided for @devicesRecoveryCodeHint.
  ///
  /// In en, this message translates to:
  /// **'The code decrypts the recovery certificate for this one action. It is not stored.'**
  String get devicesRecoveryCodeHint;

  /// No description provided for @devicesTargetInvite.
  ///
  /// In en, this message translates to:
  /// **'New device invitation'**
  String get devicesTargetInvite;

  /// No description provided for @devicesTargetInviteHint.
  ///
  /// In en, this message translates to:
  /// **'Select Show QR on the new device.\nScan its QR code or paste its invitation.'**
  String get devicesTargetInviteHint;

  /// No description provided for @devicesShowMyInvite.
  ///
  /// In en, this message translates to:
  /// **'On your other device open\nMy devices → Link new device.\nChoose Scan and scan this QR code or paste the copied invitation.'**
  String get devicesShowMyInvite;

  /// No description provided for @devicesPrepare.
  ///
  /// In en, this message translates to:
  /// **'Prepare secure link'**
  String get devicesPrepare;

  /// Switch on the join-an-identity sheet: pull files above the auto-download size along with the copied history.
  ///
  /// In en, this message translates to:
  /// **'Also download heavy media from the history'**
  String get devicesHistoryHeavyMedia;

  /// No description provided for @devicesHistoryHeavyMediaHint.
  ///
  /// In en, this message translates to:
  /// **'Files above your auto-download size come with the history for the next 24 hours. Off: they stay as links and download when you open them.'**
  String get devicesHistoryHeavyMediaHint;

  /// No description provided for @devicesAdoptionQrTitle.
  ///
  /// In en, this message translates to:
  /// **'Scan this on the new device'**
  String get devicesAdoptionQrTitle;

  /// No description provided for @devicesAdoptionQrHint.
  ///
  /// In en, this message translates to:
  /// **'Keep this screen open. On the new device, scan or paste this code. Once the new device is ready, send the encrypted setup from here.'**
  String get devicesAdoptionQrHint;

  /// No description provided for @browserLinkQr.
  ///
  /// In en, this message translates to:
  /// **'Show QR sequence for the browser'**
  String get browserLinkQr;

  /// No description provided for @browserLinkQrHint.
  ///
  /// In en, this message translates to:
  /// **'In the browser, scan the reply. Keep the camera pointed at this screen until it reads all parts.'**
  String get browserLinkQrHint;

  /// No description provided for @devicesQrTooLarge.
  ///
  /// In en, this message translates to:
  /// **'This code is too long to be shown as a QR code. Copy it and paste it on the other device, or send the encrypted setup over the network instead.'**
  String get devicesQrTooLarge;

  /// No description provided for @devicesSendSetup.
  ///
  /// In en, this message translates to:
  /// **'New device is ready — send setup'**
  String get devicesSendSetup;

  /// No description provided for @devicesSetupSent.
  ///
  /// In en, this message translates to:
  /// **'Encrypted setup sent'**
  String get devicesSetupSent;

  /// No description provided for @devicesJoinToken.
  ///
  /// In en, this message translates to:
  /// **'Pairing code'**
  String get devicesJoinToken;

  /// No description provided for @devicesWaitTitle.
  ///
  /// In en, this message translates to:
  /// **'Ready to receive'**
  String get devicesWaitTitle;

  /// No description provided for @devicesWaitHint.
  ///
  /// In en, this message translates to:
  /// **'On the existing device, press “send setup”. This screen will finish automatically.'**
  String get devicesWaitHint;

  /// No description provided for @devicesJoined.
  ///
  /// In en, this message translates to:
  /// **'Device linked'**
  String get devicesJoined;

  /// No description provided for @devicesInvalidToken.
  ///
  /// In en, this message translates to:
  /// **'Invalid or mismatched device setup code'**
  String get devicesInvalidToken;

  /// No description provided for @devicesExpiredToken.
  ///
  /// In en, this message translates to:
  /// **'This setup code has expired'**
  String get devicesExpiredToken;

  /// No description provided for @devicesRevoke.
  ///
  /// In en, this message translates to:
  /// **'Revoke device'**
  String get devicesRevoke;

  /// No description provided for @devicesSecretDidNotFit.
  ///
  /// In en, this message translates to:
  /// **'That secret did not open this identity. Check for a missing or extra word, and for a typo — spacing and capitals do not matter.'**
  String get devicesSecretDidNotFit;

  /// No description provided for @devicesPhraseWordCount.
  ///
  /// In en, this message translates to:
  /// **'{count} of {total} words'**
  String devicesPhraseWordCount(int count, int total);

  /// No description provided for @onboardCertFreshTitle.
  ///
  /// In en, this message translates to:
  /// **'Save access to your identity'**
  String get onboardCertFreshTitle;

  /// No description provided for @onboardCodeRandom.
  ///
  /// In en, this message translates to:
  /// **'Random'**
  String get onboardCodeRandom;

  /// No description provided for @onboardCodeCustom.
  ///
  /// In en, this message translates to:
  /// **'Custom'**
  String get onboardCodeCustom;

  /// No description provided for @onboardCodeNone.
  ///
  /// In en, this message translates to:
  /// **'No code'**
  String get onboardCodeNone;

  /// No description provided for @onboardCodeRepeat.
  ///
  /// In en, this message translates to:
  /// **'Repeat recovery code'**
  String get onboardCodeRepeat;

  /// No description provided for @onboardCodeMismatch.
  ///
  /// In en, this message translates to:
  /// **'Codes do not match'**
  String get onboardCodeMismatch;

  /// No description provided for @onboardCodeRules.
  ///
  /// In en, this message translates to:
  /// **'At least 12 characters, up to 256 bytes. This code cannot be reset.'**
  String get onboardCodeRules;

  /// No description provided for @onboardCodeSaved.
  ///
  /// In en, this message translates to:
  /// **'Your recovery code protects this certificate.'**
  String get onboardCodeSaved;

  /// No description provided for @onboardUseFile.
  ///
  /// In en, this message translates to:
  /// **'Use certificate without a code'**
  String get onboardUseFile;

  /// No description provided for @onboardLocalPassword.
  ///
  /// In en, this message translates to:
  /// **'This password unlocks the app on this device.\nIt does not replace the recovery code.'**
  String get onboardLocalPassword;

  /// No description provided for @onboardCertFreshWhy.
  ///
  /// In en, this message translates to:
  /// **'Save your certificate. If you use a recovery code, keep it separate from the file.'**
  String get onboardCertFreshWhy;

  /// No description provided for @onboardCertFreshFailed.
  ///
  /// In en, this message translates to:
  /// **'The identity could not be made on this device, so none was. Nothing has been created and nothing was written. Go back and try again; if it keeps failing, this build cannot reach the component that makes keys.'**
  String get onboardCertFreshFailed;

  /// No description provided for @onboardCertFreshMustSave.
  ///
  /// In en, this message translates to:
  /// **'Save the certificate to a file first. It exists only on this screen, and nothing else can restore this identity.'**
  String get onboardCertFreshMustSave;

  /// No description provided for @onboardCertTitle.
  ///
  /// In en, this message translates to:
  /// **'A way back if every device is lost'**
  String get onboardCertTitle;

  /// No description provided for @onboardCertWhy.
  ///
  /// In en, this message translates to:
  /// **'This identity is named by a key in two halves. Your 24 words fix one of them; the other is drawn at random and exists only in the recovery certificate. The words alone will NOT bring this address back — restoring without the certificate gives a different identity, and nobody who knows you can reach the new one. Make the certificate now.'**
  String get onboardCertWhy;

  /// No description provided for @onboardCertRolePhrase.
  ///
  /// In en, this message translates to:
  /// **'The 24 words are half of the key, and the password to the certificate. On their own they restore a DIFFERENT identity — not this one.'**
  String get onboardCertRolePhrase;

  /// No description provided for @onboardCertRoleFile.
  ///
  /// In en, this message translates to:
  /// **'The certificate is the only complete copy of the key. Only it brings back the address your contacts hold.'**
  String get onboardCertRoleFile;

  /// No description provided for @onboardCertRoleCode.
  ///
  /// In en, this message translates to:
  /// **'The code unlocks the certificate. Store it APART from the file — together they are the whole identity.'**
  String get onboardCertRoleCode;

  /// No description provided for @onboardCertCreate.
  ///
  /// In en, this message translates to:
  /// **'Create the certificate'**
  String get onboardCertCreate;

  /// No description provided for @onboardCertSkip.
  ///
  /// In en, this message translates to:
  /// **'Not now'**
  String get onboardCertSkip;

  /// No description provided for @onboardCertContinue.
  ///
  /// In en, this message translates to:
  /// **'Done — continue'**
  String get onboardCertContinue;

  /// No description provided for @onboardCertLater.
  ///
  /// In en, this message translates to:
  /// **'You can do this later in Settings → Devices → “Create recovery certificate”. It will ask for the 24 words you just saved. Until a certificate exists, losing every device loses this identity — the words cannot bring it back on their own.'**
  String get onboardCertLater;

  /// No description provided for @onboardCertFailed.
  ///
  /// In en, this message translates to:
  /// **'The certificate could not be created. You can make one later from Settings → Devices.'**
  String get onboardCertFailed;

  /// No description provided for @onboardCertNotSavedYet.
  ///
  /// In en, this message translates to:
  /// **'Save the file before moving on. It exists only on this screen, and it is the only copy of half your key.'**
  String get onboardCertNotSavedYet;

  /// No description provided for @onboardRestoreCertificateBody.
  ///
  /// In en, this message translates to:
  /// **'Your identity keeps its original address. Chat history requires an archive or another device.'**
  String get onboardRestoreCertificateBody;

  /// No description provided for @onboardRestorePickCertificate.
  ///
  /// In en, this message translates to:
  /// **'Choose the certificate file'**
  String get onboardRestorePickCertificate;

  /// No description provided for @onboardRestoreCertificateFromFile.
  ///
  /// In en, this message translates to:
  /// **'Chosen from a file'**
  String get onboardRestoreCertificateFromFile;

  /// No description provided for @onboardRestoreCertificateAnother.
  ///
  /// In en, this message translates to:
  /// **'Choose a different one'**
  String get onboardRestoreCertificateAnother;

  /// No description provided for @onboardRestoreCertificateChosen.
  ///
  /// In en, this message translates to:
  /// **'Certificate for identity {id}…'**
  String onboardRestoreCertificateChosen(String id);

  /// No description provided for @onboardRestoreCodeLabel.
  ///
  /// In en, this message translates to:
  /// **'Recovery code'**
  String get onboardRestoreCodeLabel;

  /// No description provided for @onboardRestoreCodeHint.
  ///
  /// In en, this message translates to:
  /// **'Enter your own code or the one generated by xVeil.'**
  String get onboardRestoreCodeHint;

  /// No description provided for @onboardRestorePasteCertificate.
  ///
  /// In en, this message translates to:
  /// **'Or paste the certificate'**
  String get onboardRestorePasteCertificate;

  /// No description provided for @onboardRestorePasteCertificateHint.
  ///
  /// In en, this message translates to:
  /// **'Text beginning with xveil-recovery:v1: or xveil-recovery:v2: — line breaks and a label in front are fine.'**
  String get onboardRestorePasteCertificateHint;

  /// No description provided for @onboardRestoreCodeRefused.
  ///
  /// In en, this message translates to:
  /// **'This code did not work. Check the code and certificate.'**
  String get onboardRestoreCodeRefused;

  /// No description provided for @onboardRestoreCertificateSubmit.
  ///
  /// In en, this message translates to:
  /// **'Restore from the certificate'**
  String get onboardRestoreCertificateSubmit;

  /// No description provided for @onboardRestoreCertificateBad.
  ///
  /// In en, this message translates to:
  /// **'That file is not an xVeil recovery certificate, or it is damaged.'**
  String get onboardRestoreCertificateBad;

  /// No description provided for @onboardContainerInUse.
  ///
  /// In en, this message translates to:
  /// **'This password opens a container that is already on this device, with an identity in it. Go back and choose \"Open a container already on this device\" — setting up over it would replace that identity, and it cannot be brought back.'**
  String get onboardContainerInUse;

  /// No description provided for @onboardOpenExisting.
  ///
  /// In en, this message translates to:
  /// **'Open a container already on this device'**
  String get onboardOpenExisting;

  /// No description provided for @onboardOpenExistingSub.
  ///
  /// In en, this message translates to:
  /// **'If setup was started over, the data is still here and its password still opens it'**
  String get onboardOpenExistingSub;

  /// No description provided for @onboardOpenExistingBody.
  ///
  /// In en, this message translates to:
  /// **'Opening the setup or recovery screen keeps your data intact.\nEnter the password for the container already on this device.\nIf the container is missing or the password is incorrect, nothing opens.\nThis screen does not reveal whether an identity exists or can be opened.'**
  String get onboardOpenExistingBody;

  /// No description provided for @onboardOpenExistingSubmit.
  ///
  /// In en, this message translates to:
  /// **'Open'**
  String get onboardOpenExistingSubmit;

  /// No description provided for @onboardOpenExistingFailed.
  ///
  /// In en, this message translates to:
  /// **'That password opened nothing on this device.'**
  String get onboardOpenExistingFailed;

  /// No description provided for @onboardRestoreFromArchive.
  ///
  /// In en, this message translates to:
  /// **'Restore from an archive'**
  String get onboardRestoreFromArchive;

  /// No description provided for @onboardRestoreFromArchiveSub.
  ///
  /// In en, this message translates to:
  /// **'A file this identity wrote on another device, with the identity inside'**
  String get onboardRestoreFromArchiveSub;

  /// No description provided for @onboardArchiveTitle.
  ///
  /// In en, this message translates to:
  /// **'Become this device again'**
  String get onboardArchiveTitle;

  /// No description provided for @onboardArchiveBody.
  ///
  /// In en, this message translates to:
  /// **'Choose the archive you exported with “Include identity”. This install takes the identity from it now; the conversations and files are merged afterwards, from the same file.'**
  String get onboardArchiveBody;

  /// No description provided for @onboardArchivePick.
  ///
  /// In en, this message translates to:
  /// **'Choose the archive'**
  String get onboardArchivePick;

  /// No description provided for @onboardArchiveChosen.
  ///
  /// In en, this message translates to:
  /// **'Identity {id}…, written {when}'**
  String onboardArchiveChosen(String id, String when);

  /// No description provided for @onboardArchiveNoIdentity.
  ///
  /// In en, this message translates to:
  /// **'This archive carries no identity. Restore with your certificate or your 24 words first, then merge this file from Settings → Data transfer.'**
  String get onboardArchiveNoIdentity;

  /// No description provided for @onboardArchiveBad.
  ///
  /// In en, this message translates to:
  /// **'That file is not an xVeil archive, or it is damaged.'**
  String get onboardArchiveBad;

  /// No description provided for @onboardArchivePasswordLabel.
  ///
  /// In en, this message translates to:
  /// **'Archive password'**
  String get onboardArchivePasswordLabel;

  /// No description provided for @onboardArchiveSecretPhrase.
  ///
  /// In en, this message translates to:
  /// **'The 24 words of this identity'**
  String get onboardArchiveSecretPhrase;

  /// No description provided for @onboardArchiveSecretWhy.
  ///
  /// In en, this message translates to:
  /// **'The archive carries the identity key locked. This is the secret that opens it — not the archive password, which only unwraps the file.'**
  String get onboardArchiveSecretWhy;

  /// No description provided for @onboardArchiveNoCredential.
  ///
  /// In en, this message translates to:
  /// **'This archive contains only a device key. If the original device had a separate identity key, this archive cannot restore that identity. Check that this is the address you expect, or restore from the identity’s recovery certificate instead.'**
  String get onboardArchiveNoCredential;

  /// No description provided for @onboardArchiveIdentityMismatch.
  ///
  /// In en, this message translates to:
  /// **'The archive’s address does not match its device configuration or its recovery credential. Restoring it would create a different identity. Choose another archive or restore from the recovery certificate.'**
  String get onboardArchiveIdentityMismatch;

  /// No description provided for @onboardArchiveLegacyOwner.
  ///
  /// In en, this message translates to:
  /// **'This older archive identifies the device, not the identity. The recovery credential opens the identity with address {address}. Continue only if this is the identity you intended to recover.'**
  String onboardArchiveLegacyOwner(String address);

  /// No description provided for @onboardArchiveUnlock.
  ///
  /// In en, this message translates to:
  /// **'Unlock this archive'**
  String get onboardArchiveUnlock;

  /// No description provided for @onboardArchiveContinue.
  ///
  /// In en, this message translates to:
  /// **'Take the identity from this archive'**
  String get onboardArchiveContinue;

  /// No description provided for @onboardArchiveMergeLater.
  ///
  /// In en, this message translates to:
  /// **'Your conversations are not here yet. Open Settings → Account → Data transfer → Import and choose the same archive to merge them in.'**
  String get onboardArchiveMergeLater;

  /// No description provided for @devicesRevokeTitle.
  ///
  /// In en, this message translates to:
  /// **'Revoke {device}?'**
  String devicesRevokeTitle(String device);

  /// No description provided for @devicesRelinkRevoked.
  ///
  /// In en, this message translates to:
  /// **'This device was revoked. Its old key can never be trusted again — reset the device and link it with a freshly created key.'**
  String get devicesRelinkRevoked;

  /// No description provided for @devicesRevokeKeyStillCertified.
  ///
  /// In en, this message translates to:
  /// **'Not revoked: the identity document still certifies this device\'s key. Use the credential that owns the identity and try again.'**
  String get devicesRevokeKeyStillCertified;

  /// No description provided for @devicesRevokeFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not complete device revocation.'**
  String get devicesRevokeFailed;

  /// No description provided for @devicesRevokePublishFailed.
  ///
  /// In en, this message translates to:
  /// **'Device removed locally. Publication of the revocation could not be confirmed.'**
  String get devicesRevokePublishFailed;

  /// No description provided for @devicesIdentityRefreshTimedOut.
  ///
  /// In en, this message translates to:
  /// **'Timed out waiting for the node to confirm the identity document. Try again.'**
  String get devicesIdentityRefreshTimedOut;

  /// No description provided for @devicesDocumentNotAmended.
  ///
  /// In en, this message translates to:
  /// **'Not linked: the identity document could not be updated, so the device was left out. Use the credential that owns this identity and try again.'**
  String get devicesDocumentNotAmended;

  /// No description provided for @devicesOperationFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not complete device linking'**
  String get devicesOperationFailed;

  /// No description provided for @devicesCancelPending.
  ///
  /// In en, this message translates to:
  /// **'Cancel waiting'**
  String get devicesCancelPending;

  /// No description provided for @devicesRecoverySection.
  ///
  /// In en, this message translates to:
  /// **'All devices lost'**
  String get devicesRecoverySection;

  /// No description provided for @devicesCreateRecovery.
  ///
  /// In en, this message translates to:
  /// **'Create recovery certificate'**
  String get devicesCreateRecovery;

  /// No description provided for @devicesCreateRecoveryHint.
  ///
  /// In en, this message translates to:
  /// **'Preserves the same sovereign node ID if every linked device is lost'**
  String get devicesCreateRecoveryHint;

  /// No description provided for @devicesRecover.
  ///
  /// In en, this message translates to:
  /// **'Recover device registry'**
  String get devicesRecover;

  /// No description provided for @devicesRecoverHint.
  ///
  /// In en, this message translates to:
  /// **'Use a certificate and its separately stored recovery code on a fresh registry'**
  String get devicesRecoverHint;

  /// No description provided for @devicesCertificate.
  ///
  /// In en, this message translates to:
  /// **'Recovery certificate'**
  String get devicesCertificate;

  /// No description provided for @devicesCertificateHint.
  ///
  /// In en, this message translates to:
  /// **'Paste the complete recovery certificate (v1 or v2).'**
  String get devicesCertificateHint;

  /// No description provided for @devicesCertificateReady.
  ///
  /// In en, this message translates to:
  /// **'Recovery certificate created'**
  String get devicesCertificateReady;

  /// No description provided for @devicesCertificateWarning.
  ///
  /// In en, this message translates to:
  /// **'Anyone with both values controls your sovereign device identity. Store the certificate and code separately. The code is shown only now.'**
  String get devicesCertificateWarning;

  /// No description provided for @devicesCopyCertificate.
  ///
  /// In en, this message translates to:
  /// **'Copy certificate'**
  String get devicesCopyCertificate;

  /// No description provided for @devicesSaveCertificateInFolder.
  ///
  /// In en, this message translates to:
  /// **'Choose a folder and save .xvrc'**
  String get devicesSaveCertificateInFolder;

  /// No description provided for @devicesSaveCertificate.
  ///
  /// In en, this message translates to:
  /// **'Save to file'**
  String get devicesSaveCertificate;

  /// No description provided for @devicesNoBackupTitle.
  ///
  /// In en, this message translates to:
  /// **'Check your certificate backup'**
  String get devicesNoBackupTitle;

  /// No description provided for @devicesRosterUnavailable.
  ///
  /// In en, this message translates to:
  /// **'The device list could not be loaded.'**
  String get devicesRosterUnavailable;

  /// No description provided for @deviceDelegationExpiredHeadline.
  ///
  /// In en, this message translates to:
  /// **'Device credential expired according to the local clock'**
  String get deviceDelegationExpiredHeadline;

  /// No description provided for @deviceDelegationExpiredDetail.
  ///
  /// In en, this message translates to:
  /// **'According to this device’s clock, the identity membership credential has expired. Check the date and time first. If they are correct, reachable network nodes will reject an expired credential. Enter the identity recovery secret to renew it. The app unlock password is not this secret.'**
  String get deviceDelegationExpiredDetail;

  /// No description provided for @deviceDelegationClockChangedTitle.
  ///
  /// In en, this message translates to:
  /// **'Check the date and time'**
  String get deviceDelegationClockChangedTitle;

  /// No description provided for @deviceDelegationClockChangedBody.
  ///
  /// In en, this message translates to:
  /// **'The clock may already have been wrong at startup. Check the reading before renewing. If it is incorrect, cancel renewal, correct the clock and restart xVeil.'**
  String get deviceDelegationClockChangedBody;

  /// No description provided for @deviceDelegationClockConfirm.
  ///
  /// In en, this message translates to:
  /// **'Confirm date and time'**
  String get deviceDelegationClockConfirm;

  /// No description provided for @deviceDelegationNotYetValidHeadline.
  ///
  /// In en, this message translates to:
  /// **'Device credential is not yet valid'**
  String get deviceDelegationNotYetValidHeadline;

  /// No description provided for @deviceDelegationNotYetValidDetail.
  ///
  /// In en, this message translates to:
  /// **'The signed device credential has not yet become valid according to this device’s clock. Check the date and time; enable automatic clock synchronization if available. Correct the clock before renewing the credential.'**
  String get deviceDelegationNotYetValidDetail;

  /// No description provided for @deviceDelegationUnavailableHeadline.
  ///
  /// In en, this message translates to:
  /// **'Device credential cannot be checked'**
  String get deviceDelegationUnavailableHeadline;

  /// No description provided for @deviceDelegationTimeUnavailableHeadline.
  ///
  /// In en, this message translates to:
  /// **'Certificate time is not confirmed'**
  String get deviceDelegationTimeUnavailableHeadline;

  /// No description provided for @deviceDelegationTimeUnavailableDetail.
  ///
  /// In en, this message translates to:
  /// **'Veil is waiting for a verified time interval to check the device certificate. It will retry automatically.'**
  String get deviceDelegationTimeUnavailableDetail;

  /// No description provided for @deviceDelegationUnavailableDetail.
  ///
  /// In en, this message translates to:
  /// **'The device credential could not be read or verified for this identity and device. This does not establish that the network nodes are unreachable. Check My devices.'**
  String get deviceDelegationUnavailableDetail;

  /// No description provided for @identityMaterialUnavailableDetail.
  ///
  /// In en, this message translates to:
  /// **'The saved identity data could not be reconstructed. The node was not started, so it will not connect using a different identity address. Keep the local data and recover this identity from its saved archive or recovery certificate.'**
  String get identityMaterialUnavailableDetail;

  /// No description provided for @deviceDelegationRecoveryUnavailable.
  ///
  /// In en, this message translates to:
  /// **'The recovery credential could not be read. Check the identity’s recovery data before trying to renew again.'**
  String get deviceDelegationRecoveryUnavailable;

  /// No description provided for @deviceDelegationRenewedRestart.
  ///
  /// In en, this message translates to:
  /// **'The renewed credential is saved, but the running node did not confirm it. Restart xVeil to apply it.'**
  String get deviceDelegationRenewedRestart;

  /// No description provided for @devicesDelegationExpiringTitle.
  ///
  /// In en, this message translates to:
  /// **'This device needs renewing'**
  String get devicesDelegationExpiringTitle;

  /// No description provided for @devicesDelegationExpiringBody.
  ///
  /// In en, this message translates to:
  /// **'Its certificate of membership runs out soon. Enter your secret once and it is renewed — the device keeps its key and its address.'**
  String get devicesDelegationExpiringBody;

  /// No description provided for @devicesRenewNow.
  ///
  /// In en, this message translates to:
  /// **'Renew'**
  String get devicesRenewNow;

  /// No description provided for @devicesRenewed.
  ///
  /// In en, this message translates to:
  /// **'Renewed. This device is vouched for again.'**
  String get devicesRenewed;

  /// No description provided for @devicesRenewFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not renew. Check the secret and try again.'**
  String get devicesRenewFailed;

  /// No description provided for @devicesNoBackupBody.
  ///
  /// In en, this message translates to:
  /// **'This device has no record of saving the certificate to a file. If you have the file, check it and its separately stored code. Otherwise, tap here to save the certificate.'**
  String get devicesNoBackupBody;

  /// No description provided for @devicesCertificateSaved.
  ///
  /// In en, this message translates to:
  /// **'Saved. Keep the recovery code or password separate from the certificate.'**
  String get devicesCertificateSaved;

  /// No description provided for @devicesLoadCertificate.
  ///
  /// In en, this message translates to:
  /// **'Load from file'**
  String get devicesLoadCertificate;

  /// No description provided for @devicesCopyCode.
  ///
  /// In en, this message translates to:
  /// **'Copy recovery code'**
  String get devicesCopyCode;

  /// No description provided for @devicesCertificateCopiedClears.
  ///
  /// In en, this message translates to:
  /// **'Certificate copied. The clipboard will be cleared in {seconds} seconds.'**
  String devicesCertificateCopiedClears(int seconds);

  /// No description provided for @devicesCodeCopiedClears.
  ///
  /// In en, this message translates to:
  /// **'Recovery code copied. The clipboard will be cleared in {seconds} seconds.'**
  String devicesCodeCopiedClears(int seconds);

  /// No description provided for @devicesTokenCopiedClears.
  ///
  /// In en, this message translates to:
  /// **'Setup token copied. The clipboard will be cleared in {seconds} seconds.'**
  String devicesTokenCopiedClears(int seconds);

  /// No description provided for @devicesRecovered.
  ///
  /// In en, this message translates to:
  /// **'Device registry recovered with the same sovereign node ID'**
  String get devicesRecovered;

  /// No description provided for @devicesFreshRegistryRequired.
  ///
  /// In en, this message translates to:
  /// **'Recovery requires a fresh device registry'**
  String get devicesFreshRegistryRequired;

  /// No description provided for @actionReject.
  ///
  /// In en, this message translates to:
  /// **'Reject'**
  String get actionReject;

  /// No description provided for @cloudDocumentInvites.
  ///
  /// In en, this message translates to:
  /// **'Shared document invitations ({count})'**
  String cloudDocumentInvites(int count);

  /// No description provided for @cloudDocumentInviteFrom.
  ///
  /// In en, this message translates to:
  /// **'Invitation from {sender}'**
  String cloudDocumentInviteFrom(String sender);

  /// No description provided for @cloudDocumentInviteKind.
  ///
  /// In en, this message translates to:
  /// **'Encrypted {kind} document · inactive until accepted'**
  String cloudDocumentInviteKind(String kind);

  /// No description provided for @cloudDocumentAdopted.
  ///
  /// In en, this message translates to:
  /// **'Shared document added'**
  String get cloudDocumentAdopted;

  /// No description provided for @cloudDocumentReplaceHistoryTitle.
  ///
  /// In en, this message translates to:
  /// **'Replace the local version?'**
  String get cloudDocumentReplaceHistoryTitle;

  /// No description provided for @cloudDocumentReplaceHistoryBody.
  ///
  /// In en, this message translates to:
  /// **'The invitation does not contain all changes saved on this device. Cancel to keep the local version and copy any important content before accepting. Replacing it discards these local changes.'**
  String get cloudDocumentReplaceHistoryBody;

  /// No description provided for @cloudDocumentReplaceHistory.
  ///
  /// In en, this message translates to:
  /// **'Replace local version'**
  String get cloudDocumentReplaceHistory;

  /// No description provided for @cloudRichGrantSuspended.
  ///
  /// In en, this message translates to:
  /// **'Access or saved state changed. Your unsaved draft is kept here; copy it before closing.'**
  String get cloudRichGrantSuspended;

  /// No description provided for @cloudDocumentAdoptFailed.
  ///
  /// In en, this message translates to:
  /// **'The invitation could not be verified'**
  String get cloudDocumentAdoptFailed;

  /// No description provided for @cloudDocumentRejected.
  ///
  /// In en, this message translates to:
  /// **'Invitation removed'**
  String get cloudDocumentRejected;

  /// No description provided for @cloudSharedNew.
  ///
  /// In en, this message translates to:
  /// **'New shared document'**
  String get cloudSharedNew;

  /// No description provided for @cloudSharedDocuments.
  ///
  /// In en, this message translates to:
  /// **'Shared documents ({count})'**
  String cloudSharedDocuments(int count);

  /// No description provided for @cloudSharedDocument.
  ///
  /// In en, this message translates to:
  /// **'Shared {kind} · {id}'**
  String cloudSharedDocument(String kind, String id);

  /// No description provided for @cloudSharedMembers.
  ///
  /// In en, this message translates to:
  /// **'{count} members · epoch {epoch} · {role}'**
  String cloudSharedMembers(int count, int epoch, String role);

  /// No description provided for @cloudSharedPickContact.
  ///
  /// In en, this message translates to:
  /// **'Invite an accepted contact'**
  String get cloudSharedPickContact;

  /// No description provided for @cloudSharedRole.
  ///
  /// In en, this message translates to:
  /// **'Document role'**
  String get cloudSharedRole;

  /// No description provided for @cloudSharedRoleOwner.
  ///
  /// In en, this message translates to:
  /// **'Owner'**
  String get cloudSharedRoleOwner;

  /// No description provided for @cloudSharedRoleEditor.
  ///
  /// In en, this message translates to:
  /// **'Editor'**
  String get cloudSharedRoleEditor;

  /// No description provided for @cloudSharedRoleViewer.
  ///
  /// In en, this message translates to:
  /// **'Viewer'**
  String get cloudSharedRoleViewer;

  /// No description provided for @cloudSharedCreated.
  ///
  /// In en, this message translates to:
  /// **'Shared document created and invitation queued'**
  String get cloudSharedCreated;

  /// No description provided for @cloudSharedRecoveredSnapshot.
  ///
  /// In en, this message translates to:
  /// **'The current saved state could not be confirmed. The readable saved version is shown read-only. Try again to read the current state.'**
  String get cloudSharedRecoveredSnapshot;

  /// No description provided for @cloudSharedReadFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not read the saved shared documents. Try again.'**
  String get cloudSharedReadFailed;

  /// No description provided for @cloudSharedFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not update the shared document'**
  String get cloudSharedFailed;

  /// No description provided for @cloudSharedPartial.
  ///
  /// In en, this message translates to:
  /// **'Saved locally, but delivery was not queued for every member'**
  String get cloudSharedPartial;

  /// No description provided for @cloudSharedAddMember.
  ///
  /// In en, this message translates to:
  /// **'Add member'**
  String get cloudSharedAddMember;

  /// No description provided for @cloudSharedRevoke.
  ///
  /// In en, this message translates to:
  /// **'Revoke access'**
  String get cloudSharedRevoke;

  /// No description provided for @cloudSharedRevokeTitle.
  ///
  /// In en, this message translates to:
  /// **'Revoke access for {member}?'**
  String cloudSharedRevokeTitle(String member);

  /// No description provided for @cloudSharedRotate.
  ///
  /// In en, this message translates to:
  /// **'Rotate encryption key'**
  String get cloudSharedRotate;

  /// No description provided for @cloudSharedRotateTitle.
  ///
  /// In en, this message translates to:
  /// **'Rotate the document key for every member?'**
  String get cloudSharedRotateTitle;

  /// No description provided for @cloudSharedCompact.
  ///
  /// In en, this message translates to:
  /// **'Compact history'**
  String get cloudSharedCompact;

  /// No description provided for @cloudSharedCompactTitle.
  ///
  /// In en, this message translates to:
  /// **'Ask current editors to confirm the exact synchronized state, then automatically replace the old encrypted history with a signed checkpoint? Offline editors will safely delay compaction. Current content, access and edit continuity are preserved.'**
  String get cloudSharedCompactTitle;

  /// No description provided for @cloudSharedResend.
  ///
  /// In en, this message translates to:
  /// **'Resend invitation'**
  String get cloudSharedResend;

  /// No description provided for @cloudSharedQueued.
  ///
  /// In en, this message translates to:
  /// **'Update queued'**
  String get cloudSharedQueued;

  /// No description provided for @cloudRichTitle.
  ///
  /// In en, this message translates to:
  /// **'Shared note'**
  String get cloudRichTitle;

  /// No description provided for @cloudRichCollaborative.
  ///
  /// In en, this message translates to:
  /// **'Encrypted collaborative editing'**
  String get cloudRichCollaborative;

  /// No description provided for @cloudRichReadOnly.
  ///
  /// In en, this message translates to:
  /// **'Read-only access'**
  String get cloudRichReadOnly;

  /// No description provided for @cloudRichManage.
  ///
  /// In en, this message translates to:
  /// **'Members and access'**
  String get cloudRichManage;

  /// No description provided for @cloudRichSave.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get cloudRichSave;

  /// No description provided for @cloudRichSaved.
  ///
  /// In en, this message translates to:
  /// **'Shared note saved and queued'**
  String get cloudRichSaved;

  /// No description provided for @cloudRichFailed.
  ///
  /// In en, this message translates to:
  /// **'The shared note could not be updated'**
  String get cloudRichFailed;

  /// No description provided for @cloudRichHint.
  ///
  /// In en, this message translates to:
  /// **'Write together…'**
  String get cloudRichHint;

  /// No description provided for @cloudRichRemotePending.
  ///
  /// In en, this message translates to:
  /// **'A remote change arrived while you were editing. Saving preserves both changes.'**
  String get cloudRichRemotePending;

  /// No description provided for @cloudRichRecovered.
  ///
  /// In en, this message translates to:
  /// **'An offline edit survived a concurrent deletion and was recovered here.'**
  String get cloudRichRecovered;

  /// No description provided for @cloudRichInvalid.
  ///
  /// In en, this message translates to:
  /// **'An authenticated but invalid edit was kept inert.'**
  String get cloudRichInvalid;

  /// No description provided for @cloudRichDelete.
  ///
  /// In en, this message translates to:
  /// **'Delete visible version'**
  String get cloudRichDelete;

  /// No description provided for @cloudRichDeleteTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete the version visible here?'**
  String get cloudRichDeleteTitle;

  /// No description provided for @cloudRichDeleteBody.
  ///
  /// In en, this message translates to:
  /// **'This deletion covers only changes already visible on this device. A concurrent offline edit is preserved and will reappear for review instead of being lost.'**
  String get cloudRichDeleteBody;

  /// No description provided for @cloudRichDeleted.
  ///
  /// In en, this message translates to:
  /// **'Visible version deleted; concurrent edits remain recoverable'**
  String get cloudRichDeleted;

  /// No description provided for @cloudRichBold.
  ///
  /// In en, this message translates to:
  /// **'Bold'**
  String get cloudRichBold;

  /// No description provided for @cloudRichItalic.
  ///
  /// In en, this message translates to:
  /// **'Italic'**
  String get cloudRichItalic;

  /// No description provided for @cloudRichUnderline.
  ///
  /// In en, this message translates to:
  /// **'Underline'**
  String get cloudRichUnderline;

  /// No description provided for @cloudRichStrike.
  ///
  /// In en, this message translates to:
  /// **'Strikethrough'**
  String get cloudRichStrike;

  /// No description provided for @cloudRichCode.
  ///
  /// In en, this message translates to:
  /// **'Inline code'**
  String get cloudRichCode;

  /// No description provided for @cloudRichParagraph.
  ///
  /// In en, this message translates to:
  /// **'Paragraph'**
  String get cloudRichParagraph;

  /// No description provided for @cloudRichHeading1.
  ///
  /// In en, this message translates to:
  /// **'Heading 1'**
  String get cloudRichHeading1;

  /// No description provided for @cloudRichHeading2.
  ///
  /// In en, this message translates to:
  /// **'Heading 2'**
  String get cloudRichHeading2;

  /// No description provided for @cloudRichQuote.
  ///
  /// In en, this message translates to:
  /// **'Quote'**
  String get cloudRichQuote;

  /// No description provided for @cloudRichBullet.
  ///
  /// In en, this message translates to:
  /// **'Bullet'**
  String get cloudRichBullet;

  /// No description provided for @cloudRichCodeBlock.
  ///
  /// In en, this message translates to:
  /// **'Code block'**
  String get cloudRichCodeBlock;

  /// No description provided for @cloudSharedPickKind.
  ///
  /// In en, this message translates to:
  /// **'Shared document type'**
  String get cloudSharedPickKind;

  /// No description provided for @cloudKindNote.
  ///
  /// In en, this message translates to:
  /// **'Note'**
  String get cloudKindNote;

  /// No description provided for @cloudKindTasks.
  ///
  /// In en, this message translates to:
  /// **'Task list'**
  String get cloudKindTasks;

  /// No description provided for @cloudKindCalendar.
  ///
  /// In en, this message translates to:
  /// **'Calendar'**
  String get cloudKindCalendar;

  /// No description provided for @cloudKindFiles.
  ///
  /// In en, this message translates to:
  /// **'Shared folder'**
  String get cloudKindFiles;

  /// No description provided for @cloudTasksTitle.
  ///
  /// In en, this message translates to:
  /// **'Shared tasks'**
  String get cloudTasksTitle;

  /// No description provided for @cloudCalendarTitle.
  ///
  /// In en, this message translates to:
  /// **'Shared calendar'**
  String get cloudCalendarTitle;

  /// No description provided for @cloudCollectionCollaborative.
  ///
  /// In en, this message translates to:
  /// **'Encrypted collaborative collection'**
  String get cloudCollectionCollaborative;

  /// No description provided for @cloudCollectionEmptyTasks.
  ///
  /// In en, this message translates to:
  /// **'No tasks yet'**
  String get cloudCollectionEmptyTasks;

  /// No description provided for @cloudCollectionEmptyEvents.
  ///
  /// In en, this message translates to:
  /// **'No events yet'**
  String get cloudCollectionEmptyEvents;

  /// No description provided for @cloudTaskAdd.
  ///
  /// In en, this message translates to:
  /// **'Add task'**
  String get cloudTaskAdd;

  /// No description provided for @cloudTaskEdit.
  ///
  /// In en, this message translates to:
  /// **'Edit task'**
  String get cloudTaskEdit;

  /// No description provided for @cloudTaskTitle.
  ///
  /// In en, this message translates to:
  /// **'Task'**
  String get cloudTaskTitle;

  /// No description provided for @cloudTaskNotes.
  ///
  /// In en, this message translates to:
  /// **'Notes'**
  String get cloudTaskNotes;

  /// No description provided for @cloudTaskDue.
  ///
  /// In en, this message translates to:
  /// **'Due date'**
  String get cloudTaskDue;

  /// No description provided for @cloudTaskNoDue.
  ///
  /// In en, this message translates to:
  /// **'No due date'**
  String get cloudTaskNoDue;

  /// No description provided for @cloudEventAdd.
  ///
  /// In en, this message translates to:
  /// **'Add event'**
  String get cloudEventAdd;

  /// No description provided for @cloudEventEdit.
  ///
  /// In en, this message translates to:
  /// **'Edit event'**
  String get cloudEventEdit;

  /// No description provided for @cloudEventTitle.
  ///
  /// In en, this message translates to:
  /// **'Event'**
  String get cloudEventTitle;

  /// No description provided for @cloudEventStart.
  ///
  /// In en, this message translates to:
  /// **'Starts'**
  String get cloudEventStart;

  /// No description provided for @cloudEventEnd.
  ///
  /// In en, this message translates to:
  /// **'Ends'**
  String get cloudEventEnd;

  /// No description provided for @cloudEventAllDay.
  ///
  /// In en, this message translates to:
  /// **'All day'**
  String get cloudEventAllDay;

  /// No description provided for @cloudEventLocation.
  ///
  /// In en, this message translates to:
  /// **'Location'**
  String get cloudEventLocation;

  /// No description provided for @cloudCollectionDelete.
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get cloudCollectionDelete;

  /// No description provided for @cloudCollectionDeleteTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete \"{title}\"?'**
  String cloudCollectionDeleteTitle(String title);

  /// No description provided for @cloudCollectionSaved.
  ///
  /// In en, this message translates to:
  /// **'Change saved and queued'**
  String get cloudCollectionSaved;

  /// No description provided for @cloudCollectionFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not update this shared collection'**
  String get cloudCollectionFailed;

  /// No description provided for @cloudCollectionInvalidRange.
  ///
  /// In en, this message translates to:
  /// **'The event must end after it starts'**
  String get cloudCollectionInvalidRange;

  /// No description provided for @cloudCollectionInvalid.
  ///
  /// In en, this message translates to:
  /// **'An authenticated but invalid change was kept inert.'**
  String get cloudCollectionInvalid;

  /// No description provided for @spaceRulesTitle.
  ///
  /// In en, this message translates to:
  /// **'Community rules'**
  String get spaceRulesTitle;

  /// No description provided for @spaceRulesEmpty.
  ///
  /// In en, this message translates to:
  /// **'This community has not published rules yet.'**
  String get spaceRulesEmpty;

  /// No description provided for @spaceRulesPublish.
  ///
  /// In en, this message translates to:
  /// **'Publish rules'**
  String get spaceRulesPublish;

  /// No description provided for @spaceRulesPublishVersion.
  ///
  /// In en, this message translates to:
  /// **'Publish rules version {version}'**
  String spaceRulesPublishVersion(int version);

  /// No description provided for @spaceRulesFullText.
  ///
  /// In en, this message translates to:
  /// **'Full rules'**
  String get spaceRulesFullText;

  /// No description provided for @spaceRulesSummary.
  ///
  /// In en, this message translates to:
  /// **'Short summary'**
  String get spaceRulesSummary;

  /// No description provided for @spaceRulesEffectiveDate.
  ///
  /// In en, this message translates to:
  /// **'Effective date'**
  String get spaceRulesEffectiveDate;

  /// No description provided for @spaceRulesEffective.
  ///
  /// In en, this message translates to:
  /// **'Effective {date}'**
  String spaceRulesEffective(String date);

  /// No description provided for @spaceRulesVersion.
  ///
  /// In en, this message translates to:
  /// **'Version {version}'**
  String spaceRulesVersion(int version);

  /// No description provided for @spaceRulesAccept.
  ///
  /// In en, this message translates to:
  /// **'Accept rules'**
  String get spaceRulesAccept;

  /// No description provided for @spaceRulesAccepted.
  ///
  /// In en, this message translates to:
  /// **'Rules accepted'**
  String get spaceRulesAccepted;

  /// No description provided for @spaceRulesAcceptanceRequired.
  ///
  /// In en, this message translates to:
  /// **'Please review and accept the current rules'**
  String get spaceRulesAcceptanceRequired;

  /// No description provided for @spaceRulesHistory.
  ///
  /// In en, this message translates to:
  /// **'Previous versions'**
  String get spaceRulesHistory;

  /// No description provided for @spaceModerationTitle.
  ///
  /// In en, this message translates to:
  /// **'Moderation'**
  String get spaceModerationTitle;

  /// No description provided for @spaceModerationEmpty.
  ///
  /// In en, this message translates to:
  /// **'No moderation actions have been recorded.'**
  String get spaceModerationEmpty;

  /// No description provided for @spaceModerationAdd.
  ///
  /// In en, this message translates to:
  /// **'New moderation action'**
  String get spaceModerationAdd;

  /// No description provided for @spaceModerationTarget.
  ///
  /// In en, this message translates to:
  /// **'Member'**
  String get spaceModerationTarget;

  /// No description provided for @spaceModerationAction.
  ///
  /// In en, this message translates to:
  /// **'Action'**
  String get spaceModerationAction;

  /// No description provided for @spaceModerationReason.
  ///
  /// In en, this message translates to:
  /// **'Reason'**
  String get spaceModerationReason;

  /// No description provided for @spaceModerationDuration.
  ///
  /// In en, this message translates to:
  /// **'Duration'**
  String get spaceModerationDuration;

  /// No description provided for @spaceModerationNoExpiry.
  ///
  /// In en, this message translates to:
  /// **'Until revoked'**
  String get spaceModerationNoExpiry;

  /// No description provided for @spaceModerationOneHour.
  ///
  /// In en, this message translates to:
  /// **'1 hour'**
  String get spaceModerationOneHour;

  /// No description provided for @spaceModerationOneDay.
  ///
  /// In en, this message translates to:
  /// **'24 hours'**
  String get spaceModerationOneDay;

  /// No description provided for @spaceModerationOneWeek.
  ///
  /// In en, this message translates to:
  /// **'7 days'**
  String get spaceModerationOneWeek;

  /// No description provided for @spaceModerationActive.
  ///
  /// In en, this message translates to:
  /// **'Active'**
  String get spaceModerationActive;

  /// No description provided for @spaceModerationExpired.
  ///
  /// In en, this message translates to:
  /// **'Expired'**
  String get spaceModerationExpired;

  /// No description provided for @spaceModerationRevoked.
  ///
  /// In en, this message translates to:
  /// **'Revoked'**
  String get spaceModerationRevoked;

  /// No description provided for @spaceModerationRevoke.
  ///
  /// In en, this message translates to:
  /// **'Revoke action'**
  String get spaceModerationRevoke;

  /// No description provided for @spaceModerationRevokeReason.
  ///
  /// In en, this message translates to:
  /// **'Reason for revocation'**
  String get spaceModerationRevokeReason;

  /// No description provided for @spaceModerationWarning.
  ///
  /// In en, this message translates to:
  /// **'Warning'**
  String get spaceModerationWarning;

  /// No description provided for @spaceModerationDeleteMessage.
  ///
  /// In en, this message translates to:
  /// **'Remove message'**
  String get spaceModerationDeleteMessage;

  /// No description provided for @spaceModerationDeletePost.
  ///
  /// In en, this message translates to:
  /// **'Remove publication'**
  String get spaceModerationDeletePost;

  /// No description provided for @spaceModerationRestrictPublishing.
  ///
  /// In en, this message translates to:
  /// **'Temporarily restrict publications'**
  String get spaceModerationRestrictPublishing;

  /// No description provided for @spaceModerationRestrictMessages.
  ///
  /// In en, this message translates to:
  /// **'Prevent sending messages'**
  String get spaceModerationRestrictMessages;

  /// No description provided for @spaceModerationRestrictVoice.
  ///
  /// In en, this message translates to:
  /// **'Prevent joining voice channels'**
  String get spaceModerationRestrictVoice;

  /// No description provided for @spaceModerationMute.
  ///
  /// In en, this message translates to:
  /// **'Mute messages and voice'**
  String get spaceModerationMute;

  /// No description provided for @spaceModerationTimeout.
  ///
  /// In en, this message translates to:
  /// **'Timeout'**
  String get spaceModerationTimeout;

  /// No description provided for @spaceModerationTemporaryBan.
  ///
  /// In en, this message translates to:
  /// **'Temporary ban'**
  String get spaceModerationTemporaryBan;

  /// No description provided for @spaceModerationPermanentBan.
  ///
  /// In en, this message translates to:
  /// **'Permanent ban'**
  String get spaceModerationPermanentBan;

  /// No description provided for @spaceModerationUntil.
  ///
  /// In en, this message translates to:
  /// **'Until {date}'**
  String spaceModerationUntil(String date);

  /// No description provided for @spaceModerationAppealsTitle.
  ///
  /// In en, this message translates to:
  /// **'Moderation appeals'**
  String get spaceModerationAppealsTitle;

  /// No description provided for @spaceModerationAppealAction.
  ///
  /// In en, this message translates to:
  /// **'Appeal'**
  String get spaceModerationAppealAction;

  /// No description provided for @spaceModerationAppealDialogTitle.
  ///
  /// In en, this message translates to:
  /// **'Appeal moderation action'**
  String get spaceModerationAppealDialogTitle;

  /// No description provided for @spaceModerationAppealText.
  ///
  /// In en, this message translates to:
  /// **'Explain why this action should be reviewed'**
  String get spaceModerationAppealText;

  /// No description provided for @spaceModerationAppealSent.
  ///
  /// In en, this message translates to:
  /// **'Appeal sent'**
  String get spaceModerationAppealSent;

  /// No description provided for @spaceModerationAppealPending.
  ///
  /// In en, this message translates to:
  /// **'Awaiting review'**
  String get spaceModerationAppealPending;

  /// No description provided for @spaceModerationAppealRejected.
  ///
  /// In en, this message translates to:
  /// **'Appeal rejected'**
  String get spaceModerationAppealRejected;

  /// No description provided for @spaceModerationAppealRevoked.
  ///
  /// In en, this message translates to:
  /// **'Action revoked after review'**
  String get spaceModerationAppealRevoked;

  /// No description provided for @spaceModerationAppealAcknowledged.
  ///
  /// In en, this message translates to:
  /// **'Appeal accepted; removed content cannot be restored'**
  String get spaceModerationAppealAcknowledged;

  /// No description provided for @spaceModerationAppealFrom.
  ///
  /// In en, this message translates to:
  /// **'Appeal from {node}'**
  String spaceModerationAppealFrom(String node);

  /// No description provided for @spaceModerationAppealReview.
  ///
  /// In en, this message translates to:
  /// **'Review appeal'**
  String get spaceModerationAppealReview;

  /// No description provided for @spaceModerationAppealDecisionReason.
  ///
  /// In en, this message translates to:
  /// **'Decision explanation'**
  String get spaceModerationAppealDecisionReason;

  /// No description provided for @spaceModerationAppealDecisionReject.
  ///
  /// In en, this message translates to:
  /// **'Uphold action'**
  String get spaceModerationAppealDecisionReject;

  /// No description provided for @spaceModerationAppealDecisionRevoke.
  ///
  /// In en, this message translates to:
  /// **'Revoke action'**
  String get spaceModerationAppealDecisionRevoke;

  /// No description provided for @spaceModerationAppealDecisionAcknowledge.
  ///
  /// In en, this message translates to:
  /// **'Accept without restoration'**
  String get spaceModerationAppealDecisionAcknowledge;

  /// No description provided for @spaceAbuseReportAction.
  ///
  /// In en, this message translates to:
  /// **'Report'**
  String get spaceAbuseReportAction;

  /// No description provided for @spaceAbuseReportDialogTitle.
  ///
  /// In en, this message translates to:
  /// **'Report a violation'**
  String get spaceAbuseReportDialogTitle;

  /// No description provided for @spaceAbuseReportCategory.
  ///
  /// In en, this message translates to:
  /// **'Report reason'**
  String get spaceAbuseReportCategory;

  /// No description provided for @spaceAbuseReportCategorySpam.
  ///
  /// In en, this message translates to:
  /// **'Spam or fraud'**
  String get spaceAbuseReportCategorySpam;

  /// No description provided for @spaceAbuseReportCategoryHarassment.
  ///
  /// In en, this message translates to:
  /// **'Harassment or abuse'**
  String get spaceAbuseReportCategoryHarassment;

  /// No description provided for @spaceAbuseReportCategoryViolence.
  ///
  /// In en, this message translates to:
  /// **'Violence or threats'**
  String get spaceAbuseReportCategoryViolence;

  /// No description provided for @spaceAbuseReportCategorySexualContent.
  ///
  /// In en, this message translates to:
  /// **'Sexual content'**
  String get spaceAbuseReportCategorySexualContent;

  /// No description provided for @spaceAbuseReportCategoryIllegalContent.
  ///
  /// In en, this message translates to:
  /// **'Illegal content'**
  String get spaceAbuseReportCategoryIllegalContent;

  /// No description provided for @spaceAbuseReportCategoryMisinformation.
  ///
  /// In en, this message translates to:
  /// **'Harmful misinformation'**
  String get spaceAbuseReportCategoryMisinformation;

  /// No description provided for @spaceAbuseReportCategoryOther.
  ///
  /// In en, this message translates to:
  /// **'Other'**
  String get spaceAbuseReportCategoryOther;

  /// No description provided for @spaceAbuseReportDetails.
  ///
  /// In en, this message translates to:
  /// **'Details (optional)'**
  String get spaceAbuseReportDetails;

  /// No description provided for @spaceAbuseReportDetailsRequired.
  ///
  /// In en, this message translates to:
  /// **'Add details when choosing Other'**
  String get spaceAbuseReportDetailsRequired;

  /// No description provided for @spaceAbuseReportSent.
  ///
  /// In en, this message translates to:
  /// **'Report sent to moderators'**
  String get spaceAbuseReportSent;

  /// No description provided for @spaceAbuseReportsTitle.
  ///
  /// In en, this message translates to:
  /// **'Reports'**
  String get spaceAbuseReportsTitle;

  /// No description provided for @spaceAbuseReportFrom.
  ///
  /// In en, this message translates to:
  /// **'Report from {node}'**
  String spaceAbuseReportFrom(String node);

  /// No description provided for @spaceAbuseReportPost.
  ///
  /// In en, this message translates to:
  /// **'Publication'**
  String get spaceAbuseReportPost;

  /// No description provided for @spaceAbuseReportComment.
  ///
  /// In en, this message translates to:
  /// **'Comment'**
  String get spaceAbuseReportComment;

  /// No description provided for @spaceAbuseReportOpenContent.
  ///
  /// In en, this message translates to:
  /// **'Open content'**
  String get spaceAbuseReportOpenContent;

  /// No description provided for @spaceAbuseReportReview.
  ///
  /// In en, this message translates to:
  /// **'Review report'**
  String get spaceAbuseReportReview;

  /// No description provided for @spaceAbuseReportDecisionReason.
  ///
  /// In en, this message translates to:
  /// **'Decision explanation'**
  String get spaceAbuseReportDecisionReason;

  /// No description provided for @spaceAbuseReportDecisionDismiss.
  ///
  /// In en, this message translates to:
  /// **'Dismiss report'**
  String get spaceAbuseReportDecisionDismiss;

  /// No description provided for @spaceAbuseReportDecisionResolve.
  ///
  /// In en, this message translates to:
  /// **'Mark resolved'**
  String get spaceAbuseReportDecisionResolve;

  /// No description provided for @spaceAbuseReportDecisionRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove content'**
  String get spaceAbuseReportDecisionRemove;

  /// No description provided for @spaceAbuseReportPending.
  ///
  /// In en, this message translates to:
  /// **'Awaiting review'**
  String get spaceAbuseReportPending;

  /// No description provided for @spaceAbuseReportDismissed.
  ///
  /// In en, this message translates to:
  /// **'No violation found'**
  String get spaceAbuseReportDismissed;

  /// No description provided for @spaceAbuseReportResolved.
  ///
  /// In en, this message translates to:
  /// **'Resolved'**
  String get spaceAbuseReportResolved;

  /// No description provided for @spaceAbuseReportRemoved.
  ///
  /// In en, this message translates to:
  /// **'Content removed'**
  String get spaceAbuseReportRemoved;

  /// No description provided for @profileTitle.
  ///
  /// In en, this message translates to:
  /// **'Profiles'**
  String get profileTitle;

  /// No description provided for @profileSettingsHint.
  ///
  /// In en, this message translates to:
  /// **'Run a separate installation from its own container'**
  String get profileSettingsHint;

  /// No description provided for @profileExplainer.
  ///
  /// In en, this message translates to:
  /// **'A profile is a separate installation: its own container, its own password, its own identities. Nothing is shared between profiles. Use one to keep a test build away from your real data.'**
  String get profileExplainer;

  /// No description provided for @profileDefaultName.
  ///
  /// In en, this message translates to:
  /// **'Default (production)'**
  String get profileDefaultName;

  /// No description provided for @profileRunningNow.
  ///
  /// In en, this message translates to:
  /// **'Running now'**
  String get profileRunningNow;

  /// Shown when the active-profile pointer file could not be written durably; the selection is not applied so the screen never claims a switch that will not happen.
  ///
  /// In en, this message translates to:
  /// **'Could not save the profile choice.'**
  String get profileChoiceNotSaved;

  /// No description provided for @profileRestartRequired.
  ///
  /// In en, this message translates to:
  /// **'Restart xVeil to switch profile'**
  String get profileRestartRequired;

  /// No description provided for @profileSwitchNote.
  ///
  /// In en, this message translates to:
  /// **'The chosen profile is remembered and applies on the next launch. On desktop you can also pass --profile <name>; on a phone, set XVEIL_PROFILE before launch.'**
  String get profileSwitchNote;

  /// No description provided for @profileCreateTitle.
  ///
  /// In en, this message translates to:
  /// **'New profile'**
  String get profileCreateTitle;

  /// No description provided for @profileCreateFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not create the profile.'**
  String get profileCreateFailed;

  /// No description provided for @profileNameHint.
  ///
  /// In en, this message translates to:
  /// **'for example: testing'**
  String get profileNameHint;

  /// No description provided for @profileNameRule.
  ///
  /// In en, this message translates to:
  /// **'Lower-case letters, digits, dot, dash, underscore. Up to 32 characters.'**
  String get profileNameRule;

  /// No description provided for @profileRevealed.
  ///
  /// In en, this message translates to:
  /// **'Profiles unlocked'**
  String get profileRevealed;

  /// No description provided for @commonCreate.
  ///
  /// In en, this message translates to:
  /// **'Create'**
  String get commonCreate;

  /// No description provided for @folderSyncTitle.
  ///
  /// In en, this message translates to:
  /// **'Folder sync'**
  String get folderSyncTitle;

  /// No description provided for @folderSyncHint.
  ///
  /// In en, this message translates to:
  /// **'Mirror a folder on this computer with a folder in Storage'**
  String get folderSyncHint;

  /// No description provided for @folderSyncEmpty.
  ///
  /// In en, this message translates to:
  /// **'No folders are being mirrored yet.'**
  String get folderSyncEmpty;

  /// No description provided for @folderSyncRegistryLoading.
  ///
  /// In en, this message translates to:
  /// **'Reading saved folder sync settings…'**
  String get folderSyncRegistryLoading;

  /// No description provided for @folderSyncRegistryUnreadable.
  ///
  /// In en, this message translates to:
  /// **'Could not read the saved folder sync list. No changes were written. Try again.'**
  String get folderSyncRegistryUnreadable;

  /// No description provided for @folderSyncHistoryUnreadable.
  ///
  /// In en, this message translates to:
  /// **'Could not read this folder’s sync history. Sync is paused for this folder until the history can be read.'**
  String get folderSyncHistoryUnreadable;

  /// No description provided for @folderSyncChangeFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not save the folder sync change. Check storage and try again.'**
  String get folderSyncChangeFailed;

  /// No description provided for @folderSyncAdd.
  ///
  /// In en, this message translates to:
  /// **'Add a folder'**
  String get folderSyncAdd;

  /// No description provided for @folderSyncRunNow.
  ///
  /// In en, this message translates to:
  /// **'Sync now'**
  String get folderSyncRunNow;

  /// No description provided for @folderSyncStopUnreadable.
  ///
  /// In en, this message translates to:
  /// **'Stop mirroring this folder? This action does not delete local or cloud files. Its unreadable sync history will be kept. You can add the folder again as a new pair.'**
  String get folderSyncStopUnreadable;

  /// No description provided for @folderSyncRemove.
  ///
  /// In en, this message translates to:
  /// **'Stop mirroring'**
  String get folderSyncRemove;

  /// No description provided for @folderSyncNever.
  ///
  /// In en, this message translates to:
  /// **'Not synced yet'**
  String get folderSyncNever;

  /// No description provided for @folderSyncRefused.
  ///
  /// In en, this message translates to:
  /// **'Stopped: {reason}'**
  String folderSyncRefused(String reason);

  /// No description provided for @folderSyncConflictsTitle.
  ///
  /// In en, this message translates to:
  /// **'Needs your decision'**
  String get folderSyncConflictsTitle;

  /// No description provided for @folderSyncConflictExplain.
  ///
  /// In en, this message translates to:
  /// **'This file changed here and in Storage at the same time. Nothing was overwritten. Choose which copy to keep, then sync again.'**
  String get folderSyncConflictExplain;

  /// No description provided for @folderSyncKeepLocal.
  ///
  /// In en, this message translates to:
  /// **'Keep the one on this computer'**
  String get folderSyncKeepLocal;

  /// No description provided for @folderSyncKeepCloud.
  ///
  /// In en, this message translates to:
  /// **'Keep the one in Storage'**
  String get folderSyncKeepCloud;

  /// No description provided for @folderSyncCloudRoot.
  ///
  /// In en, this message translates to:
  /// **'Storage root'**
  String get folderSyncCloudRoot;

  /// No description provided for @folderSyncBusy.
  ///
  /// In en, this message translates to:
  /// **'Syncing…'**
  String get folderSyncBusy;

  /// No description provided for @folderSyncDeleteWarning.
  ///
  /// In en, this message translates to:
  /// **'Deleting a file here deletes it in Storage too.'**
  String get folderSyncDeleteWarning;

  /// No description provided for @folderSyncNotAddedTitle.
  ///
  /// In en, this message translates to:
  /// **'This folder was not added'**
  String get folderSyncNotAddedTitle;

  /// No description provided for @folderSyncNotAdded.
  ///
  /// In en, this message translates to:
  /// **'{reason}. Nothing was mirrored and nothing on this computer was changed. Choose a different folder — one inside your home folder, where only your own account can write.'**
  String folderSyncNotAdded(String reason);

  /// No description provided for @folderSyncRefusedOverlap.
  ///
  /// In en, this message translates to:
  /// **'it overlaps a folder that is already synced'**
  String get folderSyncRefusedOverlap;

  /// No description provided for @folderSyncRefusedUnresolvable.
  ///
  /// In en, this message translates to:
  /// **'the real location behind {path} could not be resolved ({detail})'**
  String folderSyncRefusedUnresolvable(String path, String detail);

  /// No description provided for @folderSyncRefusedUnreadable.
  ///
  /// In en, this message translates to:
  /// **'the permissions of {path} could not be read'**
  String folderSyncRefusedUnreadable(String path);

  /// No description provided for @folderSyncAclReadRisk.
  ///
  /// In en, this message translates to:
  /// **'The accounts below have access to this folder. Review who may see files synced from the cloud.'**
  String get folderSyncAclReadRisk;

  /// No description provided for @folderSyncWriteAccessDenied.
  ///
  /// In en, this message translates to:
  /// **'The operating system denied writing or deleting {path}. Check the folder and file permissions.'**
  String folderSyncWriteAccessDenied(String path);

  /// No description provided for @folderSyncWriteCannotVerify.
  ///
  /// In en, this message translates to:
  /// **'xVeil could not save or remove {path}. Check that the folder is available and your account can write to it.'**
  String folderSyncWriteCannotVerify(String path);

  /// No description provided for @folderSyncScanAccessDenied.
  ///
  /// In en, this message translates to:
  /// **'The operating system denied access to this folder or its sync files. Check the permissions or ask your administrator.'**
  String get folderSyncScanAccessDenied;

  /// No description provided for @folderSyncScanUnavailable.
  ///
  /// In en, this message translates to:
  /// **'xVeil could not open or verify this folder for sync. Check that the folder and drive are available, then try again.'**
  String get folderSyncScanUnavailable;

  /// No description provided for @folderSyncScanBusy.
  ///
  /// In en, this message translates to:
  /// **'Another operation is using the folder. Try again when it finishes.'**
  String get folderSyncScanBusy;

  /// No description provided for @folderSyncScanRootChanged.
  ///
  /// In en, this message translates to:
  /// **'The folder changed during the check. Check the path and try again.'**
  String get folderSyncScanRootChanged;

  /// No description provided for @folderSyncReadAccessDenied.
  ///
  /// In en, this message translates to:
  /// **'The operating system denied access to {path}. Check the file’s permissions or ask your administrator.'**
  String folderSyncReadAccessDenied(String path);

  /// No description provided for @folderSyncReadCannotVerify.
  ///
  /// In en, this message translates to:
  /// **'xVeil could not verify a safe read of {path}. Check that the folder is available and the file is inside it.'**
  String folderSyncReadCannotVerify(String path);

  /// No description provided for @folderSyncAclRisk.
  ///
  /// In en, this message translates to:
  /// **'The accounts below can change files in this folder. Their edits may be synced to the cloud. Deletions will not propagate for this folder.'**
  String get folderSyncAclRisk;

  /// No description provided for @folderSyncAclAccept.
  ///
  /// In en, this message translates to:
  /// **'Allow sync for these permissions'**
  String get folderSyncAclAccept;

  /// No description provided for @folderSyncAclReview.
  ///
  /// In en, this message translates to:
  /// **'Review folder permissions'**
  String get folderSyncAclReview;

  /// No description provided for @folderSyncRefusedPathChanged.
  ///
  /// In en, this message translates to:
  /// **'This path no longer points to the folder you approved. To sync the new folder, remove this pair and add the folder again.'**
  String get folderSyncRefusedPathChanged;

  /// No description provided for @folderSyncRefusedWritable.
  ///
  /// In en, this message translates to:
  /// **'{path} can be written by other accounts on this computer, so what is mirrored into it could be redirected somewhere else'**
  String folderSyncRefusedWritable(String path);

  /// No description provided for @settingsCopyDiagnostics.
  ///
  /// In en, this message translates to:
  /// **'Copy diagnostic report'**
  String get settingsCopyDiagnostics;

  /// No description provided for @settingsCopyDiagnosticsHint.
  ///
  /// In en, this message translates to:
  /// **'Diagnostic build. Startup stages and network and call counters are kept until the app closes. Includes the current system time at export. No message text, keys, addresses or filenames. Send only if you choose to.'**
  String get settingsCopyDiagnosticsHint;

  /// No description provided for @settingsSaveDiagnostics.
  ///
  /// In en, this message translates to:
  /// **'Save diagnostic report'**
  String get settingsSaveDiagnostics;

  /// No description provided for @settingsDiagnosticsSaved.
  ///
  /// In en, this message translates to:
  /// **'Diagnostic report saved'**
  String get settingsDiagnosticsSaved;

  /// No description provided for @settingsDiagnosticsSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not save the report. You can copy it instead.'**
  String get settingsDiagnosticsSaveFailed;

  /// No description provided for @settingsCopyErrors.
  ///
  /// In en, this message translates to:
  /// **'Copy error report'**
  String get settingsCopyErrors;

  /// No description provided for @settingsCopyErrorsHint.
  ///
  /// In en, this message translates to:
  /// **'A JSON summary of recent failures: error types and code locations only — no error text, contacts or identity.'**
  String get settingsCopyErrorsHint;

  /// No description provided for @settingsCopyErrorsDone.
  ///
  /// In en, this message translates to:
  /// **'Error report copied ({count, plural, =0{no failures recorded} =1{1 failure} other{{count} failures}})'**
  String settingsCopyErrorsDone(int count);

  /// No description provided for @errorLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t load this'**
  String get errorLoadFailed;

  /// No description provided for @errorLoadFailedHint.
  ///
  /// In en, this message translates to:
  /// **'The details are in Settings → Copy error report.'**
  String get errorLoadFailedHint;

  /// No description provided for @firstModelsTitle.
  ///
  /// In en, this message translates to:
  /// **'Speech recognition and translation'**
  String get firstModelsTitle;

  /// No description provided for @firstModelsBody.
  ///
  /// In en, this message translates to:
  /// **'Download models to transcribe voice messages and translate chats on your device.\n\nYou can also download them later in {settings} → {data}.'**
  String firstModelsBody(String settings, String data);

  /// No description provided for @firstModelsLater.
  ///
  /// In en, this message translates to:
  /// **'Later'**
  String get firstModelsLater;

  /// No description provided for @voiceModelDownload.
  ///
  /// In en, this message translates to:
  /// **'Download the speech model'**
  String get voiceModelDownload;

  /// No description provided for @voiceModelSize.
  ///
  /// In en, this message translates to:
  /// **'57 MB, once for the whole app'**
  String get voiceModelSize;

  /// No description provided for @voiceModelDownloading.
  ///
  /// In en, this message translates to:
  /// **'Downloading the speech model…'**
  String get voiceModelDownloading;

  /// No description provided for @voiceModelFailed.
  ///
  /// In en, this message translates to:
  /// **'Download failed — tap to retry'**
  String get voiceModelFailed;

  /// No description provided for @voiceModelInstalled.
  ///
  /// In en, this message translates to:
  /// **'Speech model installed'**
  String get voiceModelInstalled;

  /// No description provided for @voiceModelRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove the speech model'**
  String get voiceModelRemove;

  /// No description provided for @voiceModelRemoveHint.
  ///
  /// In en, this message translates to:
  /// **'Frees 57 MB. Transcription stops working until you fetch it again.'**
  String get voiceModelRemoveHint;

  /// No description provided for @modelBundleTranslate.
  ///
  /// In en, this message translates to:
  /// **'Translation model'**
  String get modelBundleTranslate;

  /// No description provided for @modelBundleSpeech.
  ///
  /// In en, this message translates to:
  /// **'Speech model'**
  String get modelBundleSpeech;

  /// No description provided for @modelBundleDownload.
  ///
  /// In en, this message translates to:
  /// **'Download'**
  String get modelBundleDownload;

  /// No description provided for @modelBundleInstall.
  ///
  /// In en, this message translates to:
  /// **'Install'**
  String get modelBundleInstall;

  /// No description provided for @modelBundleInstalling.
  ///
  /// In en, this message translates to:
  /// **'Installing…'**
  String get modelBundleInstalling;

  /// No description provided for @modelBundleInstalled.
  ///
  /// In en, this message translates to:
  /// **'Installed'**
  String get modelBundleInstalled;

  /// No description provided for @modelBundleFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not install'**
  String get modelBundleFailed;

  /// No description provided for @modelBundleMissing.
  ///
  /// In en, this message translates to:
  /// **'the file is not on this device'**
  String get modelBundleMissing;

  /// No description provided for @modelBundleTooLarge.
  ///
  /// In en, this message translates to:
  /// **'the file is too large to install'**
  String get modelBundleTooLarge;

  /// No description provided for @modelBundleTrust.
  ///
  /// In en, this message translates to:
  /// **'A model decides what this app says other people wrote. Install one only from someone you trust.'**
  String get modelBundleTrust;

  /// No description provided for @voiceModelImport.
  ///
  /// In en, this message translates to:
  /// **'Install from a file…'**
  String get voiceModelImport;

  /// No description provided for @voiceModelImportHint.
  ///
  /// In en, this message translates to:
  /// **'A .veilaudio file, if someone has already downloaded it'**
  String get voiceModelImportHint;

  /// No description provided for @translationModels.
  ///
  /// In en, this message translates to:
  /// **'Translation languages'**
  String get translationModels;

  /// No description provided for @translationModelsNone.
  ///
  /// In en, this message translates to:
  /// **'No languages installed'**
  String get translationModelsNone;

  /// No description provided for @translationModelsImport.
  ///
  /// In en, this message translates to:
  /// **'Install from a file…'**
  String get translationModelsImport;

  /// No description provided for @translationModelsImporting.
  ///
  /// In en, this message translates to:
  /// **'Installing…'**
  String get translationModelsImporting;

  /// No description provided for @translationModelsFailed.
  ///
  /// In en, this message translates to:
  /// **'This file could not be installed'**
  String get translationModelsFailed;

  /// No description provided for @translationModelsRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove this language'**
  String get translationModelsRemove;

  /// No description provided for @translationModelsShare.
  ///
  /// In en, this message translates to:
  /// **'Share model file'**
  String get translationModelsShare;

  /// No description provided for @translationModelsExport.
  ///
  /// In en, this message translates to:
  /// **'Export .veiltranslate'**
  String get translationModelsExport;

  /// No description provided for @translationModelsExported.
  ///
  /// In en, this message translates to:
  /// **'Model file saved. You can send it as an ordinary chat attachment.'**
  String get translationModelsExported;

  /// No description provided for @translationModelsExportFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not export the model file'**
  String get translationModelsExportFailed;

  /// No description provided for @translationModelsHint.
  ///
  /// In en, this message translates to:
  /// **'Get a .veiltranslate file from a GitHub release or a contact. Each direction needs its own file.'**
  String get translationModelsHint;

  /// No description provided for @translationGithubTitle.
  ///
  /// In en, this message translates to:
  /// **'Download languages from GitHub'**
  String get translationGithubTitle;

  /// No description provided for @translationGithubTileHint.
  ///
  /// In en, this message translates to:
  /// **'Published .veiltranslate files in xVeil releases'**
  String get translationGithubTileHint;

  /// No description provided for @translationGithubHint.
  ///
  /// In en, this message translates to:
  /// **'Choose a direction. The download is checked against the release SHA-256 before installation.'**
  String get translationGithubHint;

  /// No description provided for @translationGithubEmpty.
  ///
  /// In en, this message translates to:
  /// **'No .veiltranslate files have been published in xVeil releases yet. You can get one from a contact and install it here.'**
  String get translationGithubEmpty;

  /// No description provided for @translationGithubFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not load models from GitHub'**
  String get translationGithubFailed;

  /// No description provided for @translationGithubNoStorage.
  ///
  /// In en, this message translates to:
  /// **'No storage is available for models on this device'**
  String get translationGithubNoStorage;

  /// No description provided for @translationGithubSourceLicense.
  ///
  /// In en, this message translates to:
  /// **'Source and license in release notes'**
  String get translationGithubSourceLicense;

  /// No description provided for @translationGithubOpenFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not open the release page'**
  String get translationGithubOpenFailed;

  /// No description provided for @voiceModelResume.
  ///
  /// In en, this message translates to:
  /// **'Continue downloading'**
  String get voiceModelResume;

  /// No description provided for @voiceModelResumeAt.
  ///
  /// In en, this message translates to:
  /// **'{percent}% already downloaded'**
  String voiceModelResumeAt(int percent);

  /// No description provided for @voiceModelCancel.
  ///
  /// In en, this message translates to:
  /// **'Stop'**
  String get voiceModelCancel;

  /// No description provided for @identityDamagedTitle.
  ///
  /// In en, this message translates to:
  /// **'This space opened, but its identity is damaged'**
  String get identityDamagedTitle;

  /// No description provided for @identityDamagedBody.
  ///
  /// In en, this message translates to:
  /// **'Your password was right — the container unlocked. What it holds where your identity should be cannot be read. This app will not go on and act as if you were someone new.'**
  String get identityDamagedBody;

  /// No description provided for @identityDamagedUntouched.
  ///
  /// In en, this message translates to:
  /// **'Nothing was changed or overwritten. Your data is still in the container exactly as it was found.'**
  String get identityDamagedUntouched;

  /// No description provided for @identityDamagedBack.
  ///
  /// In en, this message translates to:
  /// **'Back to the lock screen'**
  String get identityDamagedBack;

  /// No description provided for @backupNotExcludedTitle.
  ///
  /// In en, this message translates to:
  /// **'This device may be copying your data into its backup'**
  String get backupNotExcludedTitle;

  /// No description provided for @backupNotExcludedBody.
  ///
  /// In en, this message translates to:
  /// **'xVeil asks the system to keep its container out of iCloud and computer backups. On this device that did not take effect ({reason}). Your data stays encrypted, but a backup could show that this app holds an identity, and a copy of it could be attacked away from your phone. Turning off backup for xVeil in the system settings closes it.'**
  String backupNotExcludedBody(String reason);

  /// Subtitle under a linked device: how long ago it was last heard from, so a device that is gone for good can be recognised and unlinked.
  ///
  /// In en, this message translates to:
  /// **'Last seen {when}'**
  String devicesLastSeen(String when);

  /// No description provided for @devicesNeverSeen.
  ///
  /// In en, this message translates to:
  /// **'No connection recorded on this device yet'**
  String get devicesNeverSeen;

  /// No description provided for @devicesPairRestartFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not link devices: the phone did not start under the joined identity. Open the app on the phone and try linking again.'**
  String get devicesPairRestartFailed;

  /// No description provided for @devicesAwayLong.
  ///
  /// In en, this message translates to:
  /// **'Away a long time — consider unlinking'**
  String get devicesAwayLong;

  /// Card on the devices screen offering to unlink a device silent for a month or more.
  ///
  /// In en, this message translates to:
  /// **'{device} has not been in touch for over a month'**
  String devicesUnlinkOfferTitle(String device);

  /// No description provided for @devicesUnlinkOfferBody.
  ///
  /// In en, this message translates to:
  /// **'If it is gone for good, unlink it: its key stops being accepted and nothing more is sent to it. Messages still waiting for it are dropped.'**
  String get devicesUnlinkOfferBody;

  /// No description provided for @devicesUnlinkAction.
  ///
  /// In en, this message translates to:
  /// **'Unlink'**
  String get devicesUnlinkAction;

  /// No description provided for @settingsDevicesUnlinkOffer.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, one{1 device has been away for over a month — it can be unlinked} other{{count} devices have been away for over a month — they can be unlinked}}'**
  String settingsDevicesUnlinkOffer(int count);

  /// Foreground-service notification title while a 1:1 call is ringing in.
  ///
  /// In en, this message translates to:
  /// **'Incoming xVeil call'**
  String get callNotificationIncoming;

  /// Foreground-service notification title while dialling out.
  ///
  /// In en, this message translates to:
  /// **'Calling with xVeil'**
  String get callNotificationDialing;

  /// Foreground-service notification title while a 1:1 call is up.
  ///
  /// In en, this message translates to:
  /// **'xVeil call in progress'**
  String get callNotificationActive;

  /// Foreground-service notification title while a group room is ringing.
  ///
  /// In en, this message translates to:
  /// **'Incoming xVeil group call'**
  String get callNotificationGroupIncoming;

  /// Foreground-service notification title while a group room is live.
  ///
  /// In en, this message translates to:
  /// **'xVeil group call'**
  String get callNotificationGroup;

  /// Chat-list row hint: this contact sent a connection request. Kept short — the row ellipsizes.
  ///
  /// In en, this message translates to:
  /// **'wants to connect'**
  String get chatListWantsToConnect;

  /// Chat-list row hint: we sent a request and are waiting. Kept short.
  ///
  /// In en, this message translates to:
  /// **'request sent'**
  String get chatListRequestSent;

  /// Chat-list row hint: this contact is blocked. Kept short.
  ///
  /// In en, this message translates to:
  /// **'blocked'**
  String get chatListBlocked;

  /// Relative time, under a minute. Shown inside a longer sentence.
  ///
  /// In en, this message translates to:
  /// **'just now'**
  String get agoJustNow;

  /// Relative time in whole minutes.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 minute ago} other{{count} minutes ago}}'**
  String agoMinutes(int count);

  /// Relative time in whole hours.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 hour ago} other{{count} hours ago}}'**
  String agoHours(int count);

  /// Relative time in whole days.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 day ago} other{{count} days ago}}'**
  String agoDays(int count);

  /// Relative time in whole months (30-day approximation).
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 month ago} other{{count} months ago}}'**
  String agoMonths(int count);

  /// Relative time in whole years.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 year ago} other{{count} years ago}}'**
  String agoYears(int count);

  /// Folder-sync row: when the last pass ran, as a relative time.
  ///
  /// In en, this message translates to:
  /// **'Last synced {when}'**
  String folderSyncLastPass(String when);

  /// Helper under the paste field: what it will accept. A bare node id is NOT one of them — the parser refuses it.
  ///
  /// In en, this message translates to:
  /// **'An invite link, or @name'**
  String get inviteAcceptsHint;

  /// Button under an incoming message that translates it on this device
  ///
  /// In en, this message translates to:
  /// **'Translate'**
  String get chatTranslate;

  /// Shown while the on-device translation is running
  ///
  /// In en, this message translates to:
  /// **'Translating…'**
  String get chatTranslating;

  /// Shown when the translation engine could not produce a reading
  ///
  /// In en, this message translates to:
  /// **'Translation failed — tap to retry'**
  String get chatTranslateFailed;

  /// Tap target that hides the translation and shows the original text
  ///
  /// In en, this message translates to:
  /// **'Show original'**
  String get chatTranslationShowOriginal;

  /// Title of the sheet that picks which language to translate a message into
  ///
  /// In en, this message translates to:
  /// **'Translate into…'**
  String get chatTranslateInto;

  /// No description provided for @modelProvenanceTitleMismatch.
  ///
  /// In en, this message translates to:
  /// **'This model does not match the published one'**
  String get modelProvenanceTitleMismatch;

  /// No description provided for @modelProvenanceTitleUnknown.
  ///
  /// In en, this message translates to:
  /// **'This model cannot be checked'**
  String get modelProvenanceTitleUnknown;

  /// No description provided for @modelProvenanceBodyMismatch.
  ///
  /// In en, this message translates to:
  /// **'The hash of {files} differs from the one built into this app. Either your contact\'s copy is not the published model, or it was altered. A model runs as input to the engine that reads your microphone and your messages.'**
  String modelProvenanceBodyMismatch(String files);

  /// No description provided for @modelProvenanceBodyUnknown.
  ///
  /// In en, this message translates to:
  /// **'This build has no reference hash for this model, so there is nothing to compare it against. That is not an accusation — it means the check cannot be made here.'**
  String get modelProvenanceBodyUnknown;

  /// No description provided for @modelProvenanceInstallAnyway.
  ///
  /// In en, this message translates to:
  /// **'Install anyway'**
  String get modelProvenanceInstallAnyway;

  /// No description provided for @modelProvenanceLoadManually.
  ///
  /// In en, this message translates to:
  /// **'Find and load it myself'**
  String get modelProvenanceLoadManually;

  /// No description provided for @modelProvenanceRisk.
  ///
  /// In en, this message translates to:
  /// **'At your own risk.'**
  String get modelProvenanceRisk;

  /// No description provided for @modelSharingTitle.
  ///
  /// In en, this message translates to:
  /// **'Answer contacts asking for models'**
  String get modelSharingTitle;

  /// No description provided for @modelSharingOn.
  ///
  /// In en, this message translates to:
  /// **'Contacts can see which language and speech models you have, and ask for a copy.'**
  String get modelSharingOn;

  /// No description provided for @modelSharingOff.
  ///
  /// In en, this message translates to:
  /// **'Contacts get no answer. They cannot tell this from your having no models.'**
  String get modelSharingOff;

  /// No description provided for @askContactsTitle.
  ///
  /// In en, this message translates to:
  /// **'Which contacts have models?'**
  String get askContactsTitle;

  /// No description provided for @askContactsWaiting.
  ///
  /// In en, this message translates to:
  /// **'Only the model lists of contacts who reply appear here. To get a file, open their chat and ask them to send it. No reply does not mean they have no models.'**
  String get askContactsWaiting;

  /// No description provided for @askContactsAction.
  ///
  /// In en, this message translates to:
  /// **'Find contacts with models'**
  String get askContactsAction;

  /// No description provided for @askContactsExplanation.
  ///
  /// In en, this message translates to:
  /// **'Ask accepted contacts which translation and speech models they have. No files are transferred automatically.'**
  String get askContactsExplanation;

  /// No description provided for @modelProvenanceAskAnother.
  ///
  /// In en, this message translates to:
  /// **'Ask another contact'**
  String get modelProvenanceAskAnother;

  /// No description provided for @settingsApiTokenCopiedClears.
  ///
  /// In en, this message translates to:
  /// **'Token copied. The clipboard will be cleared in {seconds} seconds.'**
  String settingsApiTokenCopiedClears(int seconds);

  /// Heading of the onboarding step that asks whether to use the project's shared seed nodes.
  ///
  /// In en, this message translates to:
  /// **'How this device finds the network'**
  String get seedsChoiceTitle;

  /// Explains why the question is being asked at all: there is no central server to fall back on. Deliberately NOT lengthened with the scope sentence — this step is the one that has to fit on a 407x904 phone, and the scope is stated in the option bodies below.
  ///
  /// In en, this message translates to:
  /// **'xVeil has no central server and ships no list of entry nodes, so a new device needs one node it can reach before anything else happens. Choose whether this identity may look for one.'**
  String get seedsChoiceBody;

  /// What keeping the shared seed nodes costs: convenience in exchange for those nodes observing that this node exists.
  ///
  /// In en, this message translates to:
  /// **'The app finds its own way in, with nothing to configure. It asks a public index nobody operates — the one BitTorrent uses — and whoever it asks learns the address this device connects from. Not who you are.'**
  String get seedsUseBody;

  /// What refusing costs, and how far it reaches: this identity only — the answer is stored in this identity's own space, not for the device.
  ///
  /// In en, this message translates to:
  /// **'For this identity the app looks for nothing and asks nobody, so no stranger learns it exists. Other identities are unaffected. Nothing works until you add a node yourself: messages cannot be sent and none will arrive.'**
  String get seedsDeclineBody;

  /// Reassurance that the choice is not permanent.
  ///
  /// In en, this message translates to:
  /// **'You can change this later in Network settings.'**
  String get seedsChoiceChangeLater;

  /// Heading of the startup prompt shown to someone who declined and has added no node.
  ///
  /// In en, this message translates to:
  /// **'This identity cannot reach the network'**
  String get seedsReofferTitle;

  /// Body of that prompt: says why the app is not working, what the two ways out cost, and that the answer is stored for this identity alone.
  ///
  /// In en, this message translates to:
  /// **'You chose to use only nodes you add yourself, and none has been added. Until one is, no message can be sent or received. You can add your own node now, or let the app look for one — it asks a public index nobody operates, and whoever it asks learns the address this device connects from. Whichever you pick answers for this identity only.'**
  String get seedsReofferBody;

  /// Button that switches this identity onto the shared seed nodes.
  ///
  /// In en, this message translates to:
  /// **'Look for nodes'**
  String get seedsReofferUse;

  /// Button that leaves the refusal in place.
  ///
  /// In en, this message translates to:
  /// **'Keep my choice'**
  String get seedsReofferKeep;

  /// Checkbox that silences the startup prompt for good.
  ///
  /// In en, this message translates to:
  /// **'Don\'t show this again'**
  String get seedsReofferDontAsk;

  /// Heading on the network screen when this identity declined the seeds and has no node.
  ///
  /// In en, this message translates to:
  /// **'No way to reach the network yet'**
  String get seedsNoNodeTitle;

  /// Tells the person what to do next, so a deliberate choice does not read as a broken app.
  ///
  /// In en, this message translates to:
  /// **'This identity does not look for nodes, so it needs a node of your own. Add one and the app will connect.'**
  String get seedsNoNodeBody;

  /// Button leading to the screen where a node is added.
  ///
  /// In en, this message translates to:
  /// **'Add my node'**
  String get seedsNoNodeAction;

  /// Shown after the startup prompt records the shared seeds but the node reboot that would apply them now did not come back.
  ///
  /// In en, this message translates to:
  /// **'The choice is saved for this identity, but the running node could not be restarted. Close the app and open it again to connect.'**
  String get seedsRestartToApply;

  /// Shown when the preference store refused the write.
  ///
  /// In en, this message translates to:
  /// **'That choice could not be saved. It applies to this session only.'**
  String get seedsSaveFailed;

  /// No description provided for @dhtServeTitle.
  ///
  /// In en, this message translates to:
  /// **'Help other nodes'**
  String get dhtServeTitle;

  /// No description provided for @dhtServeOnSub.
  ///
  /// In en, this message translates to:
  /// **'This device stores some network records and helps other nodes find them. This increases background traffic.'**
  String get dhtServeOnSub;

  /// No description provided for @dhtServeOffSub.
  ///
  /// In en, this message translates to:
  /// **'Other nodes are asked to skip this device for storage and lookups. Fewer nodes share the load. Your chats keep working.'**
  String get dhtServeOffSub;

  /// No description provided for @dhtServeSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not save the setting'**
  String get dhtServeSaveFailed;

  /// Title of the network-settings switch that changes the shared-seed answer given during onboarding.
  ///
  /// In en, this message translates to:
  /// **'Look for available nodes'**
  String get seedsSwitchTitle;

  /// Subtitle of that switch while looking for nodes is allowed: what looking costs, and that it is answered per identity.
  ///
  /// In en, this message translates to:
  /// **'On for this identity: the app finds the network on its own, by asking a public index nobody operates. Whoever it asks there learns the address this device connects from.'**
  String get seedsSwitchOnSub;

  /// Subtitle of that switch while looking for nodes is refused: what refusing costs, and that it is answered per identity.
  ///
  /// In en, this message translates to:
  /// **'Off for this identity: only nodes you add yourself. Nothing connects until you add one. Your other identities are unaffected.'**
  String get seedsSwitchOffSub;

  /// Shown when the preference store refuses the write, and the switch therefore stays where it was.
  ///
  /// In en, this message translates to:
  /// **'That change could not be saved, so it was not applied.'**
  String get seedsSwitchSaveFailed;

  /// Per-device action: ask that device to send the history this one was linked too late to see.
  ///
  /// In en, this message translates to:
  /// **'Get data from this device'**
  String get devicesPullHistory;

  /// Subtitle for devicesPullHistory.
  ///
  /// In en, this message translates to:
  /// **'Linking only syncs from now on. This fills in what came before.'**
  String get devicesPullHistoryHint;

  /// Title of the sheet that chooses the scope of a history request.
  ///
  /// In en, this message translates to:
  /// **'What to bring over'**
  String get devicesPullTitle;

  /// Section label for the per-conversation message limit.
  ///
  /// In en, this message translates to:
  /// **'How much of each conversation'**
  String get devicesPullDepth;

  /// Option: no per-conversation limit — a full copy.
  ///
  /// In en, this message translates to:
  /// **'Everything'**
  String get devicesPullDepthAll;

  /// Option: only the newest N messages per conversation.
  ///
  /// In en, this message translates to:
  /// **'Last {count} messages'**
  String devicesPullDepthLast(int count);

  /// Section label for the optional extras of a history request.
  ///
  /// In en, this message translates to:
  /// **'Also bring'**
  String get devicesPullAlso;

  /// Extra: the call journal.
  ///
  /// In en, this message translates to:
  /// **'Call journal'**
  String get devicesPullCalls;

  /// Extra: the per-conversation read watermarks.
  ///
  /// In en, this message translates to:
  /// **'What was already read'**
  String get devicesPullReads;

  /// Extra: the reference that lets this device download a message's attached bytes.
  ///
  /// In en, this message translates to:
  /// **'Files and photos'**
  String get devicesPullFiles;

  /// Subtitle for devicesPullFiles.
  ///
  /// In en, this message translates to:
  /// **'Heavy. Without this the messages still arrive, just without their attachments.'**
  String get devicesPullFilesHint;

  /// Explains why contacts are not offered as a choice in the history-request sheet.
  ///
  /// In en, this message translates to:
  /// **'Contacts and their statuses always come with it — without them this device turns away the next message each of them sends.'**
  String get devicesPullContactsAlways;

  /// Confirm button of the history-request sheet.
  ///
  /// In en, this message translates to:
  /// **'Ask'**
  String get devicesPullConfirm;

  /// Confirmation after a history request was posted.
  ///
  /// In en, this message translates to:
  /// **'Asked {device}. What it sends appears here as it arrives — both devices have to be online.'**
  String devicesPullAsked(String device);

  /// Shown when posting a history request failed.
  ///
  /// In en, this message translates to:
  /// **'The request could not be posted to the device group.'**
  String get devicesPullNotSent;

  /// Action on the devices screen: re-send the device-group snapshot to already-linked devices. Reachable after the linking sheet was closed, which used to strand the other device waiting forever.
  ///
  /// In en, this message translates to:
  /// **'Send the encrypted setup again'**
  String get devicesResendSetup;

  /// Subtitle for devicesResendSetup.
  ///
  /// In en, this message translates to:
  /// **'For a device that is already linked but never received it'**
  String get devicesResendHint;

  /// Shown when sending the device-group snapshot ran out of time. Replaces an indefinite spinner.
  ///
  /// In en, this message translates to:
  /// **'The other device did not answer. Open xVeil there, wait for it to connect, then try again.'**
  String get devicesSendUnreachable;

  /// Shown when a snapshot send found no other member of the device group.
  ///
  /// In en, this message translates to:
  /// **'No linked device to send to yet'**
  String get devicesSendNoTargets;

  /// No description provided for @networkBackgroundSetupFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not finish setting up background operation. Check it in the network settings.'**
  String get networkBackgroundSetupFailed;

  /// Explains explicit consent to the foreground service, its visible notification and battery cost, the separate OS exemption, and where to change the choice later.
  ///
  /// In en, this message translates to:
  /// **'Allow background work to receive messages when the xVeil window is closed. Your session stays in memory and xVeil checks sign-in when you reopen it. Android shows a persistent notification and battery use may increase. On some phones, you may also need to remove battery restrictions or enable Autostart.\n\nChange your choice in Settings → Overlay network → Keep running in background.'**
  String get networkBackgroundOfferBody;

  /// Dismisses the start-up background-permission offer permanently. The setting itself stays reachable in Settings → Overlay network.
  ///
  /// In en, this message translates to:
  /// **'Don\'t ask again'**
  String get networkBackgroundNeverAsk;

  /// No description provided for @settingsStorageHardening.
  ///
  /// In en, this message translates to:
  /// **'A masking step did not complete'**
  String get settingsStorageHardening;

  /// No description provided for @settingsStorageHardeningBody.
  ///
  /// In en, this message translates to:
  /// **'One commit was written without its usual disguise: {detail}. The data is safe; what a snapshot of this file could reveal about that one write is not. Later writes are unaffected.'**
  String settingsStorageHardeningBody(String detail);

  /// No description provided for @settingsStorageHardeningDismiss.
  ///
  /// In en, this message translates to:
  /// **'Got it'**
  String get settingsStorageHardeningDismiss;

  /// No description provided for @hardeningSyncNoticeTitle.
  ///
  /// In en, this message translates to:
  /// **'Masking writes may not be on disk yet'**
  String get hardeningSyncNoticeTitle;

  /// No description provided for @hardeningSyncNoticeBody.
  ///
  /// In en, this message translates to:
  /// **'Your data is saved. The extra writes that hide WHAT changed had not reached the disk when this was reported. If the device loses power before they do, a snapshot taken afterwards can show more than it should.'**
  String get hardeningSyncNoticeBody;

  /// Header of the settings section listing the places this identity may look for nodes.
  ///
  /// In en, this message translates to:
  /// **'Where this identity looks'**
  String get meetingPointsTitle;

  /// Name of the BitTorrent Mainline DHT meeting point.
  ///
  /// In en, this message translates to:
  /// **'BitTorrent\'s public index'**
  String get meetingPointDhtBitTorrent;

  /// No description provided for @mainlineSeedsTitle.
  ///
  /// In en, this message translates to:
  /// **'Mainline DHT addresses'**
  String get mainlineSeedsTitle;

  /// No description provided for @mainlineSeedsSummary.
  ///
  /// In en, this message translates to:
  /// **'Optional. Use when starting without cached contacts or reachable bootstrap servers.'**
  String get mainlineSeedsSummary;

  /// No description provided for @mainlineSeedsHelp.
  ///
  /// In en, this message translates to:
  /// **'Ask a network operator or someone running a Mainline client for a DHT node’s public IP and UDP port. Enter up to three addresses, one per line. Nodes will see your IP. Leave blank for automatic discovery.'**
  String get mainlineSeedsHelp;

  /// No description provided for @mainlineSeedsInvalid.
  ///
  /// In en, this message translates to:
  /// **'Enter up to three distinct public IPs with ports from 1 to 65535. Enclose IPv6 in brackets.'**
  String get mainlineSeedsInvalid;

  /// What using that meeting point costs the person.
  ///
  /// In en, this message translates to:
  /// **'Millions of nodes nobody operates. The ones you ask learn the address this device connects from.'**
  String get meetingPointDhtBitTorrentSub;

  /// Name of the local-network meeting point.
  ///
  /// In en, this message translates to:
  /// **'This local network'**
  String get meetingPointLocalNetwork;

  /// What using that meeting point costs the person.
  ///
  /// In en, this message translates to:
  /// **'Only the wire in this building; it cannot leave the segment. Machines on it can see that this one is looking.'**
  String get meetingPointLocalNetworkSub;

  /// Name of the Nostr meeting point.
  ///
  /// In en, this message translates to:
  /// **'Public Nostr relays'**
  String get meetingPointNostr;

  /// What using that meeting point costs the person.
  ///
  /// In en, this message translates to:
  /// **'Ordinary web servers on port 443, so it works where the other two are blocked. The relays you ask learn the address this device connects from.'**
  String get meetingPointNostrSub;

  /// Switch: keep asking the meeting points after a peer is found.
  ///
  /// In en, this message translates to:
  /// **'Keep looking once connected'**
  String get meetingPointsAlwaysTitle;

  /// Both answers stated with what they cost.
  ///
  /// In en, this message translates to:
  /// **'Off: this identity asks only while it has no peer. On: it asks every time, which helps others find the network and costs you the asking.'**
  String get meetingPointsAlwaysSub;

  /// Shown when a meeting-point change could not be written.
  ///
  /// In en, this message translates to:
  /// **'That change could not be saved, so it was not applied.'**
  String get meetingPointsSaveFailed;

  /// Shown when every meeting point is unticked.
  ///
  /// In en, this message translates to:
  /// **'No place chosen — this identity will find nothing by itself.'**
  String get meetingPointsNoneChosen;

  /// No description provided for @transferTitle.
  ///
  /// In en, this message translates to:
  /// **'Transfer data'**
  String get transferTitle;

  /// No description provided for @transferIntro.
  ///
  /// In en, this message translates to:
  /// **'Write everything this identity holds to a file, and read it back on another device. Importing merges: what is missing is added, what is already here is left alone, and the newer of two versions wins.'**
  String get transferIntro;

  /// No description provided for @transferExportTitle.
  ///
  /// In en, this message translates to:
  /// **'Export'**
  String get transferExportTitle;

  /// No description provided for @transferContents.
  ///
  /// In en, this message translates to:
  /// **'{contacts} conversations, {messages} messages, {calls} calls'**
  String transferContents(int contacts, int messages, int calls);

  /// No description provided for @transferContentsGroups.
  ///
  /// In en, this message translates to:
  /// **'Groups and Spaces: {groups}, cloud entries: {cloud}'**
  String transferContentsGroups(int groups, int cloud);

  /// No description provided for @transferContentsGroupsNote.
  ///
  /// In en, this message translates to:
  /// **'Groups travel whole: members, history and the keys to read it. The device list does not — a restored device joins the way every device does.'**
  String get transferContentsGroupsNote;

  /// No description provided for @transferIncludeFiles.
  ///
  /// In en, this message translates to:
  /// **'Include files'**
  String get transferIncludeFiles;

  /// No description provided for @transferSizes.
  ///
  /// In en, this message translates to:
  /// **'Without files about {without} MB; with files about {with_} MB ({files} files)'**
  String transferSizes(String without, String with_, int files);

  /// No description provided for @transferOversizeFiles.
  ///
  /// In en, this message translates to:
  /// **'{count} file(s) are larger than 64 MB and will be listed by name only.'**
  String transferOversizeFiles(int count);

  /// No description provided for @transferIncludeIdentity.
  ///
  /// In en, this message translates to:
  /// **'Include the identity'**
  String get transferIncludeIdentity;

  /// No description provided for @transferIncludeIdentityHint.
  ///
  /// In en, this message translates to:
  /// **'A clean install becomes this device from one archive. The identity key travels locked: restoring it needs the secret that opens it.'**
  String get transferIncludeIdentityHint;

  /// No description provided for @transferIdentityNeedsCode.
  ///
  /// In en, this message translates to:
  /// **'To restore the identity from this archive you will need YOUR RECOVERY CODE — the one you kept beside the certificate. It is not in the file and it is not the archive password. Without it this archive restores the conversations and a different identity.'**
  String get transferIdentityNeedsCode;

  /// No description provided for @transferIdentityNeedsPhrase.
  ///
  /// In en, this message translates to:
  /// **'To restore the identity from this archive you will need YOUR 24 WORDS. They are not in the file and they are not the archive password. Without them this archive restores the conversations and a different identity.'**
  String get transferIdentityNeedsPhrase;

  /// No description provided for @transferIdentityWarning.
  ///
  /// In en, this message translates to:
  /// **'This file will BE your identity. Anyone who obtains it becomes you. Keep it as you would keep the 24 words — and prefer the password-protected export.'**
  String get transferIdentityWarning;

  /// No description provided for @transferExportOpen.
  ///
  /// In en, this message translates to:
  /// **'Save open'**
  String get transferExportOpen;

  /// No description provided for @transferExportSealed.
  ///
  /// In en, this message translates to:
  /// **'Save with a password'**
  String get transferExportSealed;

  /// No description provided for @transferExportPasswordTitle.
  ///
  /// In en, this message translates to:
  /// **'Password for the archive'**
  String get transferExportPasswordTitle;

  /// No description provided for @transferPasswordLabel.
  ///
  /// In en, this message translates to:
  /// **'Password'**
  String get transferPasswordLabel;

  /// No description provided for @transferWorking.
  ///
  /// In en, this message translates to:
  /// **'Working…'**
  String get transferWorking;

  /// No description provided for @transferExportFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not save the archive. Check the destination and try again.'**
  String get transferExportFailed;

  /// No description provided for @transferExportIdentityUnavailable.
  ///
  /// In en, this message translates to:
  /// **'The keys needed to restore this identity are unavailable. Turn off “Include the identity” to save your conversations and files.'**
  String get transferExportIdentityUnavailable;

  /// No description provided for @transferIdentitySwitched.
  ///
  /// In en, this message translates to:
  /// **'You switched identity, so this was not carried out — it belongs to the identity it was started from.'**
  String get transferIdentitySwitched;

  /// No description provided for @transferProgress.
  ///
  /// In en, this message translates to:
  /// **'{done} of {total}'**
  String transferProgress(int done, int total);

  /// No description provided for @transferExportDone.
  ///
  /// In en, this message translates to:
  /// **'Written: {records} records, {files} files, {mb} MB.'**
  String transferExportDone(int records, int files, String mb);

  /// No description provided for @transferExportFilesSkipped.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, one{The archive is missing the contents of 1 file.} other{The archive is missing the contents of {count} files.}}'**
  String transferExportFilesSkipped(int count);

  /// No description provided for @transferImportTitle.
  ///
  /// In en, this message translates to:
  /// **'Import'**
  String get transferImportTitle;

  /// No description provided for @transferImportBody.
  ///
  /// In en, this message translates to:
  /// **'Pick an archive written by this identity on another device. Nothing is applied until you confirm what is inside it.'**
  String get transferImportBody;

  /// No description provided for @transferImportPick.
  ///
  /// In en, this message translates to:
  /// **'Choose a file'**
  String get transferImportPick;

  /// No description provided for @transferImportPasswordTitle.
  ///
  /// In en, this message translates to:
  /// **'This archive is protected'**
  String get transferImportPasswordTitle;

  /// No description provided for @transferImportConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Merge this archive?'**
  String get transferImportConfirmTitle;

  /// No description provided for @transferImportConfirmBody.
  ///
  /// In en, this message translates to:
  /// **'Identity {id}…, written {when}. It holds {messages} messages and {files} files. Existing data is kept; only what is missing is added.'**
  String transferImportConfirmBody(
    String id,
    String when,
    int messages,
    int files,
  );

  /// No description provided for @transferImportAction.
  ///
  /// In en, this message translates to:
  /// **'Merge'**
  String get transferImportAction;

  /// No description provided for @transferImportDone.
  ///
  /// In en, this message translates to:
  /// **'Merged: {events} entries, {files} files restored, {settings} settings filled in.'**
  String transferImportDone(int events, int files, int settings);

  /// No description provided for @transferImportPartial.
  ///
  /// In en, this message translates to:
  /// **'Merged: {events} entries, {files} files added, {settings} settings filled in — but {failed} could not be written. Try again; what did land is kept.'**
  String transferImportPartial(int events, int files, int settings, int failed);

  /// No description provided for @transferImportInterrupted.
  ///
  /// In en, this message translates to:
  /// **'Import was interrupted. {reason} Sent for merging: {events} entries. Saved: {files} files and {settings} settings.'**
  String transferImportInterrupted(
    String reason,
    int events,
    int files,
    int settings,
  );

  /// No description provided for @transferRefusedOtherIdentity.
  ///
  /// In en, this message translates to:
  /// **'This archive belongs to a different identity. Merging it would attribute somebody else’s messages to you.'**
  String get transferRefusedOtherIdentity;

  /// No description provided for @transferImportProfileSaved.
  ///
  /// In en, this message translates to:
  /// **'Profile information was saved.'**
  String get transferImportProfileSaved;

  /// No description provided for @transferRefusedHasIdentity.
  ///
  /// In en, this message translates to:
  /// **'This archive carries an identity and this device already has one. Import it on a fresh install instead.'**
  String get transferRefusedHasIdentity;

  /// No description provided for @transferRefusedNotReady.
  ///
  /// In en, this message translates to:
  /// **'The app is not ready to merge yet — open a chat once and try again.'**
  String get transferRefusedNotReady;

  /// No description provided for @transferBadPassword.
  ///
  /// In en, this message translates to:
  /// **'Wrong password, or the archive was edited.'**
  String get transferBadPassword;

  /// No description provided for @transferTruncated.
  ///
  /// In en, this message translates to:
  /// **'The archive is incomplete — the copy did not finish.'**
  String get transferTruncated;

  /// No description provided for @transferNotAnArchive.
  ///
  /// In en, this message translates to:
  /// **'That file is not an xVeil archive.'**
  String get transferNotAnArchive;

  /// No description provided for @transferUnsupportedVersion.
  ///
  /// In en, this message translates to:
  /// **'This xVeil archive uses an unsupported format version.'**
  String get transferUnsupportedVersion;

  /// No description provided for @transferCorrupt.
  ///
  /// In en, this message translates to:
  /// **'The archive is damaged.'**
  String get transferCorrupt;

  /// No description provided for @settingsTransferHint.
  ///
  /// In en, this message translates to:
  /// **'Move everything to another device through a file'**
  String get settingsTransferHint;

  /// No description provided for @transferTooLarge.
  ///
  /// In en, this message translates to:
  /// **'The archive describes a record far larger than xVeil ever writes, so it was not read.'**
  String get transferTooLarge;

  /// No description provided for @cloudFolderShareRevokeFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not revoke the link — it may still work. Try again.'**
  String get cloudFolderShareRevokeFailed;

  /// No description provided for @callVideoPausedForAudioTitle.
  ///
  /// In en, this message translates to:
  /// **'Video paused for audio'**
  String get callVideoPausedForAudioTitle;

  /// No description provided for @callVideoPausedForAudioBody.
  ///
  /// In en, this message translates to:
  /// **'Video transmission will resume automatically when audio is stable. Your camera or screen sharing stays on.'**
  String get callVideoPausedForAudioBody;

  /// Heading of the in-call banner offering to drop video on a failing link
  ///
  /// In en, this message translates to:
  /// **'Weak connection'**
  String get callWeakLinkTitle;

  /// Banner body when this device measured that its own outbound video is not arriving
  ///
  /// In en, this message translates to:
  /// **'Your video is not getting through. Turning it off should steady the audio.'**
  String get callWeakLinkBodyLocal;

  /// Banner body when the peer asked us to stop sending video
  ///
  /// In en, this message translates to:
  /// **'Your contact\'s connection cannot carry video. Turning yours off should steady the audio.'**
  String get callWeakLinkBodyPeer;

  /// Banner action: stop sending video on this call
  ///
  /// In en, this message translates to:
  /// **'Turn off video'**
  String get callWeakLinkTurnOffVideo;

  /// Banner action: ask the peer to stop sending video too
  ///
  /// In en, this message translates to:
  /// **'Ask them too'**
  String get callWeakLinkAskPeer;

  /// Banner action: dismiss the offer and keep sending video
  ///
  /// In en, this message translates to:
  /// **'Keep video'**
  String get callWeakLinkDismiss;

  /// Confirmation shown after asking the peer to send audio only
  ///
  /// In en, this message translates to:
  /// **'Asked your contact to send audio only'**
  String get callWeakLinkAsked;

  /// No description provided for @clearRequestsTitle.
  ///
  /// In en, this message translates to:
  /// **'Requests to clear'**
  String get clearRequestsTitle;

  /// No description provided for @clearRequestsHint.
  ///
  /// In en, this message translates to:
  /// **'Chats set to ask you before clearing collect their requests here. Nothing has been erased, and the other person is not told either way.'**
  String get clearRequestsHint;

  /// No description provided for @clearRequestsEmpty.
  ///
  /// In en, this message translates to:
  /// **'Nobody has asked to clear a chat'**
  String get clearRequestsEmpty;

  /// No description provided for @clearRequestsFrom.
  ///
  /// In en, this message translates to:
  /// **'{who} asked to clear your chat'**
  String clearRequestsFrom(String who);

  /// No description provided for @clearRequestsBody.
  ///
  /// In en, this message translates to:
  /// **'Erasing removes every message of that chat from this device and your other devices. It cannot be undone.'**
  String get clearRequestsBody;

  /// No description provided for @clearRequestsKeep.
  ///
  /// In en, this message translates to:
  /// **'Keep'**
  String get clearRequestsKeep;

  /// No description provided for @clearRequestsErase.
  ///
  /// In en, this message translates to:
  /// **'Erase'**
  String get clearRequestsErase;

  /// No description provided for @clearRequestsConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Erase this chat\'s messages?'**
  String get clearRequestsConfirmTitle;

  /// No description provided for @clearRequestsConfirmBody.
  ///
  /// In en, this message translates to:
  /// **'Every message of that chat is erased here and on your other devices. It cannot be undone.'**
  String get clearRequestsConfirmBody;

  /// No description provided for @chatMenuClearPolicy.
  ///
  /// In en, this message translates to:
  /// **'Who may clear this chat at me'**
  String get chatMenuClearPolicy;

  /// No description provided for @clearPolicyAnyone.
  ///
  /// In en, this message translates to:
  /// **'Anyone in the chat'**
  String get clearPolicyAnyone;

  /// No description provided for @clearPolicyAdmins.
  ///
  /// In en, this message translates to:
  /// **'Only an administrator'**
  String get clearPolicyAdmins;

  /// No description provided for @clearPolicyAsk.
  ///
  /// In en, this message translates to:
  /// **'Ask me each time'**
  String get clearPolicyAsk;

  /// No description provided for @clearPolicyNever.
  ///
  /// In en, this message translates to:
  /// **'Nobody'**
  String get clearPolicyNever;

  /// No description provided for @clearPolicyHint.
  ///
  /// In en, this message translates to:
  /// **'Clearing history is a request, and this is your answer to it. Your own clear always applies here and on your other devices, whatever you choose. A 1:1 chat has no administrators, so \"only an administrator\" refuses.'**
  String get clearPolicyHint;

  /// No description provided for @clearRequestsNotificationTitle.
  ///
  /// In en, this message translates to:
  /// **'Somebody asked to clear a chat'**
  String get clearRequestsNotificationTitle;

  /// No description provided for @clearRequestsNotificationBody.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{One chat is waiting for your answer. Nothing has been erased.} other{{count} chats are waiting for your answer. Nothing has been erased.}}'**
  String clearRequestsNotificationBody(int count);

  /// No description provided for @groupRemoveMine.
  ///
  /// In en, this message translates to:
  /// **'Remove my messages'**
  String get groupRemoveMine;

  /// No description provided for @groupRemoveMineConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Remove your messages from this device?'**
  String get groupRemoveMineConfirmTitle;

  /// No description provided for @groupRemoveMineConfirmBody.
  ///
  /// In en, this message translates to:
  /// **'Every message you wrote in this group is erased on this device. Other members keep their copies unless they choose otherwise. It cannot be undone.'**
  String get groupRemoveMineConfirmBody;

  /// No description provided for @groupRemoveMineConfirm.
  ///
  /// In en, this message translates to:
  /// **'Remove'**
  String get groupRemoveMineConfirm;

  /// No description provided for @groupRemoveMineAskTitle.
  ///
  /// In en, this message translates to:
  /// **'Ask the others to erase them too?'**
  String get groupRemoveMineAskTitle;

  /// No description provided for @groupRemoveMineAskBody.
  ///
  /// In en, this message translates to:
  /// **'Each member\'s app answers by its owner\'s own setting: it may erase at once, ask its owner, or refuse. You are not told which.'**
  String get groupRemoveMineAskBody;

  /// No description provided for @groupRemoveMineAskNo.
  ///
  /// In en, this message translates to:
  /// **'Don\'t ask'**
  String get groupRemoveMineAskNo;

  /// No description provided for @groupRemoveMineAskYes.
  ///
  /// In en, this message translates to:
  /// **'Ask'**
  String get groupRemoveMineAskYes;

  /// No description provided for @groupEraseShared.
  ///
  /// In en, this message translates to:
  /// **'Erase messages for everyone'**
  String get groupEraseShared;

  /// No description provided for @groupEraseSharedConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Erase this group\'s messages?'**
  String get groupEraseSharedConfirmTitle;

  /// No description provided for @groupEraseSharedConfirmBody.
  ///
  /// In en, this message translates to:
  /// **'Every message in this group is erased on this device, and every member is asked to erase the same. Each member\'s app answers by its owner\'s own setting, and you are not told which. It cannot be undone.'**
  String get groupEraseSharedConfirmBody;

  /// No description provided for @groupEraseSharedConfirm.
  ///
  /// In en, this message translates to:
  /// **'Erase'**
  String get groupEraseSharedConfirm;

  /// No description provided for @groupClearPolicy.
  ///
  /// In en, this message translates to:
  /// **'Who may erase this group\'s messages at me'**
  String get groupClearPolicy;

  /// No description provided for @groupClearPolicyHint.
  ///
  /// In en, this message translates to:
  /// **'Erasing is a request, and this is your answer to it. What you erase yourself is erased here whatever you choose. \"Administrators only\" means the group\'s owner and administrators.'**
  String get groupClearPolicyHint;

  /// No description provided for @clearRequestsGroupOwn.
  ///
  /// In en, this message translates to:
  /// **'{who} asks to erase their own messages in a group'**
  String clearRequestsGroupOwn(String who);

  /// No description provided for @clearRequestsGroupAll.
  ///
  /// In en, this message translates to:
  /// **'{who} asks to erase a group\'s messages'**
  String clearRequestsGroupAll(String who);

  /// No description provided for @clearRequestsGroupBody.
  ///
  /// In en, this message translates to:
  /// **'Erasing removes those messages from this device. It cannot be undone.'**
  String get clearRequestsGroupBody;

  /// No description provided for @clearRequestsGroupOwnConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Erase this member\'s messages in the group?'**
  String get clearRequestsGroupOwnConfirmTitle;

  /// No description provided for @clearRequestsGroupAllConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Erase this group\'s messages?'**
  String get clearRequestsGroupAllConfirmTitle;

  /// No description provided for @quickUnlockTitle.
  ///
  /// In en, this message translates to:
  /// **'Quick unlock'**
  String get quickUnlockTitle;

  /// No description provided for @hideOnFocusLoss.
  ///
  /// In en, this message translates to:
  /// **'Hide content when the window loses focus'**
  String get hideOnFocusLoss;

  /// No description provided for @hideOnFocusLossHint.
  ///
  /// In en, this message translates to:
  /// **'If off, content may remain visible when switching apps. Password locking is configured separately.'**
  String get hideOnFocusLossHint;

  /// No description provided for @hideOnFocusLossError.
  ///
  /// In en, this message translates to:
  /// **'Could not save the window privacy setting.'**
  String get hideOnFocusLossError;

  /// No description provided for @macCaptureLimit.
  ///
  /// In en, this message translates to:
  /// **'On macOS, window protection may not prevent capture in full-screen recordings.'**
  String get macCaptureLimit;

  /// No description provided for @protectedScreenCaptureTitle.
  ///
  /// In en, this message translates to:
  /// **'Block screenshots and recordings on protected screens'**
  String get protectedScreenCaptureTitle;

  /// No description provided for @protectedScreenCaptureWarning.
  ///
  /// In en, this message translates to:
  /// **'This applies to the whole app profile. Recovery codes, passwords as you enter them, and other sensitive information could appear in screenshots, recordings, or screen sharing.'**
  String get protectedScreenCaptureWarning;

  /// No description provided for @protectedScreenCaptureAllow.
  ///
  /// In en, this message translates to:
  /// **'Allow capture'**
  String get protectedScreenCaptureAllow;

  /// No description provided for @protectedScreenCaptureSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not save the screen capture setting. Try again.'**
  String get protectedScreenCaptureSaveFailed;

  /// No description provided for @quickUnlockMenuHint.
  ///
  /// In en, this message translates to:
  /// **'Pattern and device authentication'**
  String get quickUnlockMenuHint;

  /// No description provided for @quickUnlockHint.
  ///
  /// In en, this message translates to:
  /// **'Choose methods for screen unlock. To also open the container after restart, enable the option below. Your normal password remains available. These choices stay on this device.'**
  String get quickUnlockHint;

  /// No description provided for @quickUnlockPattern.
  ///
  /// In en, this message translates to:
  /// **'Pattern'**
  String get quickUnlockPattern;

  /// No description provided for @quickUnlockDraw.
  ///
  /// In en, this message translates to:
  /// **'Select at least 4 distinct dots, in order. Draw or tap. Leave both grids empty to keep the existing pattern.'**
  String get quickUnlockDraw;

  /// No description provided for @quickUnlockRepeat.
  ///
  /// In en, this message translates to:
  /// **'Repeat the sequence'**
  String get quickUnlockRepeat;

  /// No description provided for @quickUnlockReset.
  ///
  /// In en, this message translates to:
  /// **'Clear both grids'**
  String get quickUnlockReset;

  /// No description provided for @quickUnlockMismatch.
  ///
  /// In en, this message translates to:
  /// **'The sequences do not match.'**
  String get quickUnlockMismatch;

  /// No description provided for @quickUnlockSystem.
  ///
  /// In en, this message translates to:
  /// **'Device authentication'**
  String get quickUnlockSystem;

  /// No description provided for @quickUnlockSystemHint.
  ///
  /// In en, this message translates to:
  /// **'Fingerprint or face recognition supported by your OS. Windows Hello may also offer a device PIN. No biometric data is stored in xVeil.'**
  String get quickUnlockSystemHint;

  /// No description provided for @quickUnlockUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Device authentication is unavailable or no biometrics are enrolled.'**
  String get quickUnlockUnavailable;

  /// No description provided for @quickUnlockReason.
  ///
  /// In en, this message translates to:
  /// **'Unlock the xVeil screen'**
  String get quickUnlockReason;

  /// No description provided for @quickUnlockSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not save. Check the password, matching patterns (at least 4 dots), or system authentication; try again after any attempt delay.'**
  String get quickUnlockSaveFailed;

  /// No description provided for @quickUnlockWithPattern.
  ///
  /// In en, this message translates to:
  /// **'Unlock with pattern'**
  String get quickUnlockWithPattern;

  /// No description provided for @nicknameUsageHint.
  ///
  /// In en, this message translates to:
  /// **'Share @name with a contact: they can enter it in Add contact. The name belongs to your identity; the node ID remains unchanged.'**
  String get nicknameUsageHint;

  /// No description provided for @avatarChoose.
  ///
  /// In en, this message translates to:
  /// **'Choose photo'**
  String get avatarChoose;

  /// No description provided for @avatarRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove photo'**
  String get avatarRemove;

  /// No description provided for @avatarSharingHint.
  ///
  /// In en, this message translates to:
  /// **'Your photo is shared with accepted contacts and linked devices. The original filename and photo metadata are removed.'**
  String get avatarSharingHint;

  /// No description provided for @avatarFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not save the photo. Choose an image up to 8 MiB and try again.'**
  String get avatarFailed;

  /// No description provided for @startupUnlockTitle.
  ///
  /// In en, this message translates to:
  /// **'Also unlock after restart'**
  String get startupUnlockTitle;

  /// No description provided for @startupUnlockBiometricOnlyHint.
  ///
  /// In en, this message translates to:
  /// **'Without re-entering the pattern, sign-in after a restart will use biometrics only. Your existing screen-lock pattern stays available.'**
  String get startupUnlockBiometricOnlyHint;

  /// No description provided for @startupUnlockHint.
  ///
  /// In en, this message translates to:
  /// **'Saves this sign-in in the OS secure store on this device. This leaves evidence that quick sign-in is configured, even while the hidden container is locked. It replaces the previously saved sign-in for this app profile. Keep your password: OS reset or biometric changes can make quick sign-in unavailable.'**
  String get startupUnlockHint;

  /// No description provided for @startupUnlockFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not unlock. Check the pattern or system confirmation; wait before retrying after repeated failures. You can always enter the container password.'**
  String get startupUnlockFailed;

  /// No description provided for @startupUnlockBiometricFailed.
  ///
  /// In en, this message translates to:
  /// **'Biometric sign-in requires a saved sign-in method. Enter your password and check the after-restart option and biometrics in Quick unlock settings.'**
  String get startupUnlockBiometricFailed;

  /// No description provided for @wipeLeftQuickUnlock.
  ///
  /// In en, this message translates to:
  /// **'saved quick sign-in in the OS secure store (removal could not be verified)'**
  String get wipeLeftQuickUnlock;

  /// No description provided for @startupUnlockConsentSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Screen lock settings were saved. xVeil could not save your choice to allow sign-in after restart.'**
  String get startupUnlockConsentSaveFailed;

  /// No description provided for @startupUnlockConsentRemoveFailed.
  ///
  /// In en, this message translates to:
  /// **'Screen lock settings were saved and the OS entry was removed. xVeil could not save the updated sign-in preference.'**
  String get startupUnlockConsentRemoveFailed;

  /// No description provided for @startupUnlockSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Screen lock settings were saved. Could not set up sign-in after restart in the system credential store. Unlock the device, then try saving again. Your container password still works.'**
  String get startupUnlockSaveFailed;

  /// No description provided for @startupUnlockDisableFailed.
  ///
  /// In en, this message translates to:
  /// **'Screen lock settings were saved. Could not confirm removal of quick sign-in after restart from OS storage.'**
  String get startupUnlockDisableFailed;

  /// No description provided for @startupUnlockReview.
  ///
  /// In en, this message translates to:
  /// **'Quick sign-in after restart could not be confirmed. To set it up again, choose a sign-in method, enter your password, and save. To turn it off, switch it off and save.'**
  String get startupUnlockReview;

  /// No description provided for @chatFileSavePermissionDenied.
  ///
  /// In en, this message translates to:
  /// **'No permission to write to this location. Choose another folder or allow access in the system file picker.'**
  String get chatFileSavePermissionDenied;

  /// No description provided for @chatFileSavedToChosenFolder.
  ///
  /// In en, this message translates to:
  /// **'File saved to the location you chose'**
  String get chatFileSavedToChosenFolder;

  /// No description provided for @chatFileDownloadedInApp.
  ///
  /// In en, this message translates to:
  /// **'Downloaded to the app folder. Use “Save as” to choose a folder in Files.'**
  String get chatFileDownloadedInApp;

  /// No description provided for @chatFileSaveAs.
  ///
  /// In en, this message translates to:
  /// **'Save as'**
  String get chatFileSaveAs;

  /// No description provided for @callLockScreenTitle.
  ///
  /// In en, this message translates to:
  /// **'Calls on the lock screen'**
  String get callLockScreenTitle;

  /// No description provided for @callLockScreenAllowed.
  ///
  /// In en, this message translates to:
  /// **'Full-screen calls allowed. Keep the node running in the background to receive calls when the app is closed.'**
  String get callLockScreenAllowed;

  /// No description provided for @callLockScreenPermissionHint.
  ///
  /// In en, this message translates to:
  /// **'Full-screen calls are disabled in Android settings.'**
  String get callLockScreenPermissionHint;

  /// No description provided for @callLockScreenPermissionUnknown.
  ///
  /// In en, this message translates to:
  /// **'xVeil could not check full-screen call permission.'**
  String get callLockScreenPermissionUnknown;

  /// No description provided for @callLockScreenSettingsFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not open Android call notification settings.'**
  String get callLockScreenSettingsFailed;

  /// No description provided for @callAlertSettingsTitle.
  ///
  /// In en, this message translates to:
  /// **'Incoming call notifications'**
  String get callAlertSettingsTitle;

  /// No description provided for @callAlertSettingsEnabled.
  ///
  /// In en, this message translates to:
  /// **'Android allows incoming call notifications.'**
  String get callAlertSettingsEnabled;

  /// No description provided for @callAlertSettingsAppBlocked.
  ///
  /// In en, this message translates to:
  /// **'Android notifications for xVeil are off.'**
  String get callAlertSettingsAppBlocked;

  /// No description provided for @callAlertSettingsChannelBlocked.
  ///
  /// In en, this message translates to:
  /// **'The Android notification channel for incoming calls is off.'**
  String get callAlertSettingsChannelBlocked;

  /// No description provided for @callAlertSettingsChannelReduced.
  ///
  /// In en, this message translates to:
  /// **'Android has lowered the importance of incoming call notifications. Full-screen calls need high importance.'**
  String get callAlertSettingsChannelReduced;

  /// No description provided for @callAlertSettingsUnknown.
  ///
  /// In en, this message translates to:
  /// **'xVeil could not check incoming call notifications in Android settings.'**
  String get callAlertSettingsUnknown;

  /// No description provided for @inviteShareTab.
  ///
  /// In en, this message translates to:
  /// **'Share'**
  String get inviteShareTab;

  /// No description provided for @inviteAddTab.
  ///
  /// In en, this message translates to:
  /// **'Add'**
  String get inviteAddTab;

  /// No description provided for @inviteShowLink.
  ///
  /// In en, this message translates to:
  /// **'Show contact link'**
  String get inviteShowLink;

  /// No description provided for @inviteNotReady.
  ///
  /// In en, this message translates to:
  /// **'Your contact QR will appear when the node is ready. You can add someone in the Add tab.'**
  String get inviteNotReady;

  /// No description provided for @callNoiseSuppression.
  ///
  /// In en, this message translates to:
  /// **'Microphone noise suppression'**
  String get callNoiseSuppression;

  /// No description provided for @callNoiseSuppressionHint.
  ///
  /// In en, this message translates to:
  /// **'Reduce background noise in your microphone. Echo cancellation stays on.'**
  String get callNoiseSuppressionHint;

  /// No description provided for @callNoiseSuppressionFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not change noise suppression.'**
  String get callNoiseSuppressionFailed;

  /// No description provided for @onboardRecoveryCertificateDetails.
  ///
  /// In en, this message translates to:
  /// **'View recovery certificate'**
  String get onboardRecoveryCertificateDetails;

  /// No description provided for @onboardRecoveryCodeOnlyNow.
  ///
  /// In en, this message translates to:
  /// **'This code is shown only now.'**
  String get onboardRecoveryCodeOnlyNow;

  /// No description provided for @quickUnlockMethods.
  ///
  /// In en, this message translates to:
  /// **'Unlock methods'**
  String get quickUnlockMethods;

  /// No description provided for @startupUnlockBrief.
  ///
  /// In en, this message translates to:
  /// **'Stores an unlock credential in the OS. Quick access will be discoverable.'**
  String get startupUnlockBrief;

  /// No description provided for @storageHiddenBrief.
  ///
  /// In en, this message translates to:
  /// **'Encrypted hidden space'**
  String get storageHiddenBrief;

  /// No description provided for @storagePlainBrief.
  ///
  /// In en, this message translates to:
  /// **'Data presence is visible on this device'**
  String get storagePlainBrief;

  /// No description provided for @storageCompactBrief.
  ///
  /// In en, this message translates to:
  /// **'Requires every identity’s password. Other identities will be deleted.'**
  String get storageCompactBrief;

  /// No description provided for @storageAutoCompactBrief.
  ///
  /// In en, this message translates to:
  /// **'Keeps only the current identity. Enable only when it is the sole identity here.'**
  String get storageAutoCompactBrief;

  /// No description provided for @storagePaddingBrief.
  ///
  /// In en, this message translates to:
  /// **'Uses less space; weaker size disguise. Takes effect after reopening.'**
  String get storagePaddingBrief;

  /// No description provided for @seedsSwitchOnBrief.
  ///
  /// In en, this message translates to:
  /// **'Discovery is on. The directory learns your network address.'**
  String get seedsSwitchOnBrief;

  /// No description provided for @seedsSwitchOffBrief.
  ///
  /// In en, this message translates to:
  /// **'Discovery is off. Add a node manually.'**
  String get seedsSwitchOffBrief;

  /// No description provided for @onboardRecoveryWhy.
  ///
  /// In en, this message translates to:
  /// **'Why keep the certificate'**
  String get onboardRecoveryWhy;

  /// No description provided for @nodeConnectTitle.
  ///
  /// In en, this message translates to:
  /// **'Connect by QR'**
  String get nodeConnectTitle;

  /// No description provided for @nodeConnectHint.
  ///
  /// In en, this message translates to:
  /// **'Run veil-connect on the server, then scan its temporary QR. Keep the terminal open.'**
  String get nodeConnectHint;

  /// No description provided for @nodeConnectLink.
  ///
  /// In en, this message translates to:
  /// **'Temporary connection code'**
  String get nodeConnectLink;

  /// No description provided for @nodeConnectTrust.
  ///
  /// In en, this message translates to:
  /// **'Connect only to your server. This QR grants control with the permissions of the account running veil-connect. It expires when the helper closes.'**
  String get nodeConnectTrust;

  /// No description provided for @nodeConnectAction.
  ///
  /// In en, this message translates to:
  /// **'Connect'**
  String get nodeConnectAction;

  /// No description provided for @nodeConnectTemporary.
  ///
  /// In en, this message translates to:
  /// **'Temporary HTTPS access'**
  String get nodeConnectTemporary;

  /// No description provided for @nodeConnectExpired.
  ///
  /// In en, this message translates to:
  /// **'Access expired. Run veil-connect again and scan the new QR.'**
  String get nodeConnectExpired;

  /// No description provided for @nodeConnectError.
  ///
  /// In en, this message translates to:
  /// **'Could not connect. Check the code, server address, port and certificate.'**
  String get nodeConnectError;

  /// No description provided for @nodeConnectRefresh.
  ///
  /// In en, this message translates to:
  /// **'Renew QR access'**
  String get nodeConnectRefresh;

  /// No description provided for @folderSyncSavedTitle.
  ///
  /// In en, this message translates to:
  /// **'Saved copies'**
  String get folderSyncSavedTitle;

  /// No description provided for @folderSyncSavedHint.
  ///
  /// In en, this message translates to:
  /// **'Save as creates a separate file. An incoming copy may be incomplete if the transfer was interrupted.'**
  String get folderSyncSavedHint;

  /// No description provided for @folderSyncSavedPrevious.
  ///
  /// In en, this message translates to:
  /// **'Previous version'**
  String get folderSyncSavedPrevious;

  /// No description provided for @folderSyncSavedIncoming.
  ///
  /// In en, this message translates to:
  /// **'Incoming copy'**
  String get folderSyncSavedIncoming;

  /// No description provided for @folderSyncSavedUnknown.
  ///
  /// In en, this message translates to:
  /// **'Copy without a recorded filename'**
  String get folderSyncSavedUnknown;

  /// No description provided for @folderSyncSavedUnreadable.
  ///
  /// In en, this message translates to:
  /// **'Cannot read this copy'**
  String get folderSyncSavedUnreadable;

  /// No description provided for @folderSyncSavedEmpty.
  ///
  /// In en, this message translates to:
  /// **'No saved copies yet.'**
  String get folderSyncSavedEmpty;

  /// No description provided for @folderSyncSavedLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not read saved copies. The folder may be busy; try refreshing the list.'**
  String get folderSyncSavedLoadFailed;

  /// No description provided for @folderSyncSavedChanged.
  ///
  /// In en, this message translates to:
  /// **'The copy changed while it was being read. Refresh the list and try saving again.'**
  String get folderSyncSavedChanged;

  /// No description provided for @folderSyncSavedSessionChanged.
  ///
  /// In en, this message translates to:
  /// **'The identity changed or was locked. Open this list again.'**
  String get folderSyncSavedSessionChanged;

  /// No description provided for @folderSyncSavedRefresh.
  ///
  /// In en, this message translates to:
  /// **'Refresh list'**
  String get folderSyncSavedRefresh;

  /// No description provided for @folderSyncSavedNext.
  ///
  /// In en, this message translates to:
  /// **'Next page'**
  String get folderSyncSavedNext;

  /// No description provided for @folderSyncSavedRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove saved copy'**
  String get folderSyncSavedRemove;

  /// No description provided for @folderSyncSavedRemoveConfirm.
  ///
  /// In en, this message translates to:
  /// **'This permanently removes the selected copy. Save it elsewhere first if you need it. The current synced file is kept. Copies still needed for recovery cannot be removed.'**
  String get folderSyncSavedRemoveConfirm;

  /// No description provided for @folderSyncSavedRemoved.
  ///
  /// In en, this message translates to:
  /// **'Saved copy removed'**
  String get folderSyncSavedRemoved;

  /// No description provided for @folderSyncSavedRemoveFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not remove this copy. It may still be needed for recovery. Refresh the list or save it elsewhere.'**
  String get folderSyncSavedRemoveFailed;

  /// No description provided for @storageEncryptedTitle.
  ///
  /// In en, this message translates to:
  /// **'Encrypted storage'**
  String get storageEncryptedTitle;

  /// No description provided for @storageEncryptedBrief.
  ///
  /// In en, this message translates to:
  /// **'Separate encrypted storage for each identity.'**
  String get storageEncryptedBrief;

  /// No description provided for @storageEncryptedBody.
  ///
  /// In en, this message translates to:
  /// **'The number of identities is visible. Space is reclaimed for this identity without touching hidden spaces.'**
  String get storageEncryptedBody;

  /// No description provided for @storageChooseIdentity.
  ///
  /// In en, this message translates to:
  /// **'Choose an identity'**
  String get storageChooseIdentity;

  /// No description provided for @storageSelectionFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not change storage. Please try again.'**
  String get storageSelectionFailed;

  /// No description provided for @storageOpenPlain.
  ///
  /// In en, this message translates to:
  /// **'Open unencrypted storage'**
  String get storageOpenPlain;

  /// No description provided for @storageOwnedCleanup.
  ///
  /// In en, this message translates to:
  /// **'Space is reclaimed automatically for this identity.'**
  String get storageOwnedCleanup;

  /// No description provided for @storageUnencryptedTitle.
  ///
  /// In en, this message translates to:
  /// **'Unencrypted storage'**
  String get storageUnencryptedTitle;

  /// No description provided for @storageUnencryptedBrief.
  ///
  /// In en, this message translates to:
  /// **'Files on this device are not protected by a password.'**
  String get storageUnencryptedBrief;

  /// No description provided for @storageUnencryptedWarning.
  ///
  /// In en, this message translates to:
  /// **'Anyone who can read this app’s files can read your messages, files and identity keys. Use this only on a trusted device.'**
  String get storageUnencryptedWarning;

  /// No description provided for @storagePlainMasterWarning.
  ///
  /// In en, this message translates to:
  /// **'This unencrypted master will store the keys of every linked identity without encryption.'**
  String get storagePlainMasterWarning;

  /// No description provided for @storageNewIdentityMode.
  ///
  /// In en, this message translates to:
  /// **'New identity storage'**
  String get storageNewIdentityMode;

  /// No description provided for @storageNewMasterMode.
  ///
  /// In en, this message translates to:
  /// **'Space storage'**
  String get storageNewMasterMode;

  /// No description provided for @identityEraseRecoveryTitle.
  ///
  /// In en, this message translates to:
  /// **'Identity deletion is unfinished'**
  String get identityEraseRecoveryTitle;

  /// No description provided for @identityEraseRecoveryBody.
  ///
  /// In en, this message translates to:
  /// **'Retry to finish the operation. Identities stay offline until it is complete.'**
  String get identityEraseRecoveryBody;

  /// No description provided for @identityEraseRecoveryHint.
  ///
  /// In en, this message translates to:
  /// **'If it still fails, save an error report.'**
  String get identityEraseRecoveryHint;

  /// No description provided for @identityEraseRecoveryLock.
  ///
  /// In en, this message translates to:
  /// **'Lock'**
  String get identityEraseRecoveryLock;

  /// No description provided for @identityEraseRecoveryFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not finish deletion. You can try again.'**
  String get identityEraseRecoveryFailed;

  /// No description provided for @identityEraseReview.
  ///
  /// In en, this message translates to:
  /// **'Review other files'**
  String get identityEraseReview;

  /// No description provided for @identityEraseReviewTitle.
  ///
  /// In en, this message translates to:
  /// **'Other files in this identity’s folder'**
  String get identityEraseReviewTitle;

  /// No description provided for @identityEraseReviewSummary.
  ///
  /// In en, this message translates to:
  /// **'Files: {files}. Folders: {directories}. Size: {bytes} bytes.'**
  String identityEraseReviewSummary(int files, int directories, int bytes);

  /// No description provided for @identityEraseReviewWarning.
  ///
  /// In en, this message translates to:
  /// **'These files are not recognized by xVeil. Delete them with this identity? This cannot be undone. Other identities will not be deleted.'**
  String get identityEraseReviewWarning;

  /// No description provided for @identityEraseReviewConfirm.
  ///
  /// In en, this message translates to:
  /// **'Delete everything in this identity'**
  String get identityEraseReviewConfirm;

  /// No description provided for @decoyStorageTitle.
  ///
  /// In en, this message translates to:
  /// **'Sign-in and storage'**
  String get decoyStorageTitle;

  /// No description provided for @decoyStorageHint.
  ///
  /// In en, this message translates to:
  /// **'To use this password, choose Hidden space on the sign-in screen. Encrypted and unencrypted identities remain listed in the public catalog. An unencrypted master exposes the keys of every identity linked to it.'**
  String get decoyStorageHint;

  /// No description provided for @identitySetupRecoveryTitle.
  ///
  /// In en, this message translates to:
  /// **'Setup was not completed'**
  String get identitySetupRecoveryTitle;

  /// No description provided for @identitySetupRecoveryBlank.
  ///
  /// In en, this message translates to:
  /// **'This space has no identity yet. You can create one here using the usual recovery certificate steps.'**
  String get identitySetupRecoveryBlank;

  /// No description provided for @identitySetupRecoveryPending.
  ///
  /// In en, this message translates to:
  /// **'Setup stopped after writing data. xVeil will not start an identity or replace those records. Save a report and return to sign-in.'**
  String get identitySetupRecoveryPending;

  /// No description provided for @identitySetupRecoveryCreate.
  ///
  /// In en, this message translates to:
  /// **'Create an identity in this space'**
  String get identitySetupRecoveryCreate;

  /// No description provided for @identitySetupRecoveryMasterTitle.
  ///
  /// In en, this message translates to:
  /// **'Were you creating a master?'**
  String get identitySetupRecoveryMasterTitle;

  /// No description provided for @identitySetupRecoveryMasterBody.
  ///
  /// In en, this message translates to:
  /// **'If you were creating a duress master, return to your original master and repeat that operation with the same password. Do not create an ordinary identity here instead.'**
  String get identitySetupRecoveryMasterBody;

  /// No description provided for @identitySetupReplayBody.
  ///
  /// In en, this message translates to:
  /// **'Finish setting up this identity from the saved data.'**
  String get identitySetupReplayBody;

  /// No description provided for @identitySetupReplayAction.
  ///
  /// In en, this message translates to:
  /// **'Finish setup'**
  String get identitySetupReplayAction;

  /// No description provided for @identitySetupReplayError.
  ///
  /// In en, this message translates to:
  /// **'Setup could not finish. Check the password; save a report if the error repeats.'**
  String get identitySetupReplayError;

  /// No description provided for @storageOwnedReclaim.
  ///
  /// In en, this message translates to:
  /// **'Reclaim space'**
  String get storageOwnedReclaim;

  /// No description provided for @storageOwnedReclaimHelp.
  ///
  /// In en, this message translates to:
  /// **'Repack this identity’s storage while preserving its messages, files and keys. Space is normally reclaimed automatically.'**
  String get storageOwnedReclaimHelp;

  /// No description provided for @profileErasurePendingTitle.
  ///
  /// In en, this message translates to:
  /// **'Storage erasure is not finished'**
  String get profileErasurePendingTitle;

  /// No description provided for @profileErasurePendingBody.
  ///
  /// In en, this message translates to:
  /// **'Some data may already have been deleted. Normal sign-in is temporarily blocked to avoid replacing data while erasure is unfinished.'**
  String get profileErasurePendingBody;

  /// No description provided for @compactOfferVisibleHint.
  ///
  /// In en, this message translates to:
  /// **'These separate stores keep their data. Unlock each to update links to hidden identities.'**
  String get compactOfferVisibleHint;

  /// No description provided for @compactOfferApprovePlaintext.
  ///
  /// In en, this message translates to:
  /// **'Allow link updates'**
  String get compactOfferApprovePlaintext;

  /// No description provided for @compactOfferOutcomeUncertain.
  ///
  /// In en, this message translates to:
  /// **'The container may already have changed. Do not repeat compaction. Reopen the app to check your identities.'**
  String get compactOfferOutcomeUncertain;

  /// No description provided for @masterSetupReplayBody.
  ///
  /// In en, this message translates to:
  /// **'Finish creating the master and its new identity from the saved plan. Existing identities will be kept.'**
  String get masterSetupReplayBody;

  /// No description provided for @masterSetupReplayPassword.
  ///
  /// In en, this message translates to:
  /// **'Master password'**
  String get masterSetupReplayPassword;

  /// No description provided for @masterSetupReplayChildPassword.
  ///
  /// In en, this message translates to:
  /// **'Password for the new identity'**
  String get masterSetupReplayChildPassword;

  /// No description provided for @masterAppendReplayBody.
  ///
  /// In en, this message translates to:
  /// **'Continue adding the new identity. Your existing data will be kept.'**
  String get masterAppendReplayBody;

  /// No description provided for @storageAclPotentialGrants.
  ///
  /// In en, this message translates to:
  /// **'The ACL lists these grants. Deny rules and group membership can limit actual access.'**
  String get storageAclPotentialGrants;

  /// No description provided for @storageAclSettingsReadOnly.
  ///
  /// In en, this message translates to:
  /// **'xVeil can read these settings. It can save changes after the file is owned by your account and other accounts lack write access.'**
  String get storageAclSettingsReadOnly;

  /// No description provided for @storageAclUnlockReadRisk.
  ///
  /// In en, this message translates to:
  /// **'Other accounts may be able to read this storage. Check the accounts and rights before deciding whether to continue.'**
  String get storageAclUnlockReadRisk;

  /// No description provided for @folderSyncConfirmRoot.
  ///
  /// In en, this message translates to:
  /// **'Confirm sync folder'**
  String get folderSyncConfirmRoot;

  /// No description provided for @folderSyncConfirmExistingRoot.
  ///
  /// In en, this message translates to:
  /// **'Confirm that {path} is the folder belonging to this sync pair. Existing sync history and deletion settings will apply.'**
  String folderSyncConfirmExistingRoot(String path);

  /// No description provided for @folderSyncWindowsRootRedirectable.
  ///
  /// In en, this message translates to:
  /// **'Windows permissions may let another account redirect {path}. Choose a folder whose path other accounts cannot redirect, or ask your administrator to review its permissions.'**
  String folderSyncWindowsRootRedirectable(String path);

  /// No description provided for @mediaCameraPermissionDenied.
  ///
  /// In en, this message translates to:
  /// **'Camera access was denied. Allow xVeil to use the camera in your system privacy settings and try again.'**
  String get mediaCameraPermissionDenied;

  /// No description provided for @mediaMicrophonePermissionDenied.
  ///
  /// In en, this message translates to:
  /// **'Microphone access was denied. Allow xVeil to use the microphone in your system privacy settings and try again.'**
  String get mediaMicrophonePermissionDenied;

  /// No description provided for @mediaPermissionCheckUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Could not check device access. Open your system privacy settings or try again.'**
  String get mediaPermissionCheckUnavailable;

  /// No description provided for @mediaScreenPermissionDeclined.
  ///
  /// In en, this message translates to:
  /// **'Screen-sharing permission was declined or the request was closed. Start sharing again and confirm the system prompt.'**
  String get mediaScreenPermissionDeclined;

  /// No description provided for @mediaScreenStartFailed.
  ///
  /// In en, this message translates to:
  /// **'Screen sharing could not start. Try again after closing any other screen capture.'**
  String get mediaScreenStartFailed;

  /// No description provided for @mediaScreenStopUnconfirmed.
  ///
  /// In en, this message translates to:
  /// **'Could not confirm that screen sharing stopped. Try again.'**
  String get mediaScreenStopUnconfirmed;

  /// No description provided for @notificationPermissionDenied.
  ///
  /// In en, this message translates to:
  /// **'System notifications are disabled for xVeil. You can enable them in system settings.'**
  String get notificationPermissionDenied;

  /// No description provided for @devicesPairLanDenied.
  ///
  /// In en, this message translates to:
  /// **'The system denied access to the local network. Check the local-network or firewall settings for xVeil, or use the other linking method below.'**
  String get devicesPairLanDenied;

  /// No description provided for @quickUnlockAuthCancelled.
  ///
  /// In en, this message translates to:
  /// **'System authentication was cancelled. Try again or use your password.'**
  String get quickUnlockAuthCancelled;

  /// No description provided for @quickUnlockAuthNotEnrolled.
  ///
  /// In en, this message translates to:
  /// **'Set up biometrics or device sign-in in your system settings, then try again.'**
  String get quickUnlockAuthNotEnrolled;

  /// No description provided for @quickUnlockAuthLockedOut.
  ///
  /// In en, this message translates to:
  /// **'System authentication is locked. Use your password and unlock biometrics in system settings.'**
  String get quickUnlockAuthLockedOut;

  /// No description provided for @quickUnlockAuthFailed.
  ///
  /// In en, this message translates to:
  /// **'The system could not authenticate you. Check the device sign-in settings or use your password.'**
  String get quickUnlockAuthFailed;

  /// No description provided for @storageAclMaintenanceBlocked.
  ///
  /// In en, this message translates to:
  /// **'This operation would replace a file whose access settings xVeil cannot preserve. Review the access settings before retrying.'**
  String get storageAclMaintenanceBlocked;

  /// No description provided for @storageAclRetryOperation.
  ///
  /// In en, this message translates to:
  /// **'Choice saved. Retry the operation when you are ready.'**
  String get storageAclRetryOperation;

  /// No description provided for @storageAclReview.
  ///
  /// In en, this message translates to:
  /// **'Review access permissions'**
  String get storageAclReview;

  /// No description provided for @startupRuntimeAccessDenied.
  ///
  /// In en, this message translates to:
  /// **'The operating system denied access to the folder used for connection control. Check your account’s permissions or choose another folder.'**
  String get startupRuntimeAccessDenied;

  /// No description provided for @plainDownloadExistingDestination.
  ///
  /// In en, this message translates to:
  /// **'A file already exists there. Pick a different name to keep that file.'**
  String get plainDownloadExistingDestination;

  /// No description provided for @exportAccessPolicyCannotBePreserved.
  ///
  /// In en, this message translates to:
  /// **'Could not preserve the existing file’s permissions. The existing file was kept. Choose a different name.'**
  String get exportAccessPolicyCannotBePreserved;

  /// No description provided for @exportDestinationChanged.
  ///
  /// In en, this message translates to:
  /// **'The destination changed while saving. Check the folder and choose a file name again.'**
  String get exportDestinationChanged;

  /// No description provided for @exportDestinationNotFile.
  ///
  /// In en, this message translates to:
  /// **'The selected path points to a directory or another object. Choose a regular file name.'**
  String get exportDestinationNotFile;

  /// No description provided for @exportPartialMayRemain.
  ///
  /// In en, this message translates to:
  /// **'An incomplete file may remain in the selected location.'**
  String get exportPartialMayRemain;

  /// No description provided for @folderSyncPropagateDeletions.
  ///
  /// In en, this message translates to:
  /// **'Sync deletions'**
  String get folderSyncPropagateDeletions;

  /// No description provided for @folderSyncPropagateDeletionsHelp.
  ///
  /// In en, this message translates to:
  /// **'Deletions are paused while other accounts can modify the folder.'**
  String get folderSyncPropagateDeletionsHelp;

  /// No description provided for @folderSyncAclTraversalRisk.
  ///
  /// In en, this message translates to:
  /// **'Other accounts can traverse this folder. They may access items by name if the item’s own permissions allow it.'**
  String get folderSyncAclTraversalRisk;

  /// No description provided for @storageAclInheritedGrants.
  ///
  /// In en, this message translates to:
  /// **'Permissions that may be inherited by items inside this folder'**
  String get storageAclInheritedGrants;

  /// No description provided for @startupUnlockVaultCancelled.
  ///
  /// In en, this message translates to:
  /// **'System authentication was cancelled. Save again to set up sign-in after restart.'**
  String get startupUnlockVaultCancelled;

  /// No description provided for @startupUnlockVaultNotEnrolled.
  ///
  /// In en, this message translates to:
  /// **'The credential store requires an enrolled biometric. Set up fingerprint or face recognition in system settings and save again.'**
  String get startupUnlockVaultNotEnrolled;

  /// No description provided for @startupUnlockVaultLockedOut.
  ///
  /// In en, this message translates to:
  /// **'The system temporarily blocked biometric authentication. Unlock your device with its passcode and try saving again.'**
  String get startupUnlockVaultLockedOut;

  /// No description provided for @startupUnlockVaultProtectionChanged.
  ///
  /// In en, this message translates to:
  /// **'The system invalidated the saved sign-in key. Review your biometric setup in system settings and save again with the container password.'**
  String get startupUnlockVaultProtectionChanged;

  /// No description provided for @startupUnlockVaultUnavailable.
  ///
  /// In en, this message translates to:
  /// **'The system credential store or biometric authentication is unavailable. Check your device and security settings before saving again.'**
  String get startupUnlockVaultUnavailable;

  /// No description provided for @networkBackgroundRequestUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Android could not open the battery exemption request. You can check this permission in system settings.'**
  String get networkBackgroundRequestUnavailable;

  /// No description provided for @mediaPermissionRestricted.
  ///
  /// In en, this message translates to:
  /// **'A system restriction blocks access to the microphone or camera.'**
  String get mediaPermissionRestricted;

  /// No description provided for @transferArchivePickFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not select an archive. Try choosing the file again.'**
  String get transferArchivePickFailed;

  /// No description provided for @transferArchiveReadFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not read the archive at {path}. {reason}'**
  String transferArchiveReadFailed(String path, String reason);

  /// No description provided for @plainDownloadChooseDestinationAgain.
  ///
  /// In en, this message translates to:
  /// **'The app could not verify the original download file. Choose a save location again.'**
  String get plainDownloadChooseDestinationAgain;

  /// No description provided for @profileAclAllowSession.
  ///
  /// In en, this message translates to:
  /// **'Allow until restart'**
  String get profileAclAllowSession;

  /// No description provided for @profileEraseExtraFiles.
  ///
  /// In en, this message translates to:
  /// **'These additional files will be deleted with this profile if you approve and retry. Deletion cannot be undone.'**
  String get profileEraseExtraFiles;

  /// No description provided for @notificationPermissionPolicy.
  ///
  /// In en, this message translates to:
  /// **'System policy blocks xVeil notifications. Ask the administrator who manages this device.'**
  String get notificationPermissionPolicy;

  /// No description provided for @notificationPermissionManifest.
  ///
  /// In en, this message translates to:
  /// **'This installation cannot post system notifications.'**
  String get notificationPermissionManifest;

  /// No description provided for @notificationPermissionUnknown.
  ///
  /// In en, this message translates to:
  /// **'xVeil could not check the system notification setting. Check your device’s notification settings.'**
  String get notificationPermissionUnknown;

  /// No description provided for @networkBackgroundPermissionUnknown.
  ///
  /// In en, this message translates to:
  /// **'xVeil could not check the system battery exemption.'**
  String get networkBackgroundPermissionUnknown;

  /// No description provided for @networkBackgroundPermissionGranted.
  ///
  /// In en, this message translates to:
  /// **'Android battery optimisation is disabled for xVeil.'**
  String get networkBackgroundPermissionGranted;

  /// No description provided for @networkBackgroundServiceInactive.
  ///
  /// In en, this message translates to:
  /// **'Background operation is enabled, but the service or CPU wake lock is not active. Transfers may slow down when the screen is off.'**
  String get networkBackgroundServiceInactive;

  /// No description provided for @networkBackgroundSystemRestricted.
  ///
  /// In en, this message translates to:
  /// **'Android may restrict background transfer speed (battery optimization or power saving).'**
  String get networkBackgroundSystemRestricted;

  /// No description provided for @networkBackgroundServiceUnknown.
  ///
  /// In en, this message translates to:
  /// **'Could not verify the actual background service state.'**
  String get networkBackgroundServiceUnknown;

  /// No description provided for @networkBackgroundServiceChangeFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not change the background service state. The switch shows the option you selected.'**
  String get networkBackgroundServiceChangeFailed;

  /// No description provided for @networkBackgroundPreferenceNotSaved.
  ///
  /// In en, this message translates to:
  /// **'Could not save your background setting. Your current choice may revert the next time the app starts.'**
  String get networkBackgroundPreferenceNotSaved;

  /// No description provided for @networkBackgroundSettingsUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Android could not open the system settings for xVeil.'**
  String get networkBackgroundSettingsUnavailable;

  /// No description provided for @exportDirectoryAccessRisk.
  ///
  /// In en, this message translates to:
  /// **'Other accounts can change entries in this folder. They may be able to move or remove the exported file.'**
  String get exportDirectoryAccessRisk;

  /// No description provided for @downloadDestinationAccessDenied.
  ///
  /// In en, this message translates to:
  /// **'The system denied access to the download destination {path}. The download is paused. Check the permissions or choose a different destination.'**
  String downloadDestinationAccessDenied(String path);

  /// No description provided for @sendSourceAccessDenied.
  ///
  /// In en, this message translates to:
  /// **'The system denied read access to {path}.'**
  String sendSourceAccessDenied(String path);

  /// No description provided for @mediaPermissionStatusUnavailable.
  ///
  /// In en, this message translates to:
  /// **'The app could not determine whether the system allows microphone or camera access.'**
  String get mediaPermissionStatusUnavailable;

  /// No description provided for @storageAclInheritedFilesAndFolders.
  ///
  /// In en, this message translates to:
  /// **'files and folders'**
  String get storageAclInheritedFilesAndFolders;

  /// No description provided for @storageAclInheritedFiles.
  ///
  /// In en, this message translates to:
  /// **'files'**
  String get storageAclInheritedFiles;

  /// No description provided for @storageAclInheritedFolders.
  ///
  /// In en, this message translates to:
  /// **'folders'**
  String get storageAclInheritedFolders;

  /// No description provided for @storageAclDirectChildrenOnly.
  ///
  /// In en, this message translates to:
  /// **'direct children only'**
  String get storageAclDirectChildrenOnly;

  /// No description provided for @trustedDeviceTitle.
  ///
  /// In en, this message translates to:
  /// **'Trusted device'**
  String get trustedDeviceTitle;

  /// No description provided for @trustedDeviceDescription.
  ///
  /// In en, this message translates to:
  /// **'Renew this identity’s device credential automatically, without entering the recovery secret again.'**
  String get trustedDeviceDescription;

  /// No description provided for @trustedDeviceRisk.
  ///
  /// In en, this message translates to:
  /// **'The recovery secret will be encrypted and its encryption key kept in this computer or phone’s secure system vault. Anyone who gains control of this device and its unlocked identity may be able to recover the identity. Enable only on a device you trust.'**
  String get trustedDeviceRisk;

  /// No description provided for @trustedDeviceEnable.
  ///
  /// In en, this message translates to:
  /// **'Trust this device'**
  String get trustedDeviceEnable;

  /// No description provided for @trustedDeviceDisable.
  ///
  /// In en, this message translates to:
  /// **'Forget device trust'**
  String get trustedDeviceDisable;

  /// No description provided for @trustedDeviceEnabled.
  ///
  /// In en, this message translates to:
  /// **'This device can renew its credential automatically.'**
  String get trustedDeviceEnabled;

  /// No description provided for @trustedDeviceOff.
  ///
  /// In en, this message translates to:
  /// **'The recovery secret will be requested when renewal is needed.'**
  String get trustedDeviceOff;

  /// No description provided for @trustedDeviceUnavailable.
  ///
  /// In en, this message translates to:
  /// **'The saved trust could not be verified or removed. You can forget it or set it up again.'**
  String get trustedDeviceUnavailable;

  /// No description provided for @trustedDeviceSetupFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not save trusted-device access. Your identity is still available; you can configure trust in My devices.'**
  String get trustedDeviceSetupFailed;

  /// No description provided for @trustedDeviceForgetFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not confirm removal of the trusted-device key. Automatic renewal is disabled for this session. Retry in My devices.'**
  String get trustedDeviceForgetFailed;

  /// No description provided for @trustedDeviceForgotten.
  ///
  /// In en, this message translates to:
  /// **'Trusted-device access removed.'**
  String get trustedDeviceForgotten;

  /// No description provided for @trustedDeviceRenewed.
  ///
  /// In en, this message translates to:
  /// **'Device credential renewed automatically.'**
  String get trustedDeviceRenewed;

  /// No description provided for @transferExportSectionsSkipped.
  ///
  /// In en, this message translates to:
  /// **'The archive may be incomplete: some group or cloud data was unavailable or exceeded the archive limits.'**
  String get transferExportSectionsSkipped;

  /// No description provided for @transferEstimateIncomplete.
  ///
  /// In en, this message translates to:
  /// **'Some group or cloud data could not be counted. The estimate is partial; export will try to read it again.'**
  String get transferEstimateIncomplete;

  /// No description provided for @transferEstimateUnknown.
  ///
  /// In en, this message translates to:
  /// **'Size has not been counted. Export can still be attempted.'**
  String get transferEstimateUnknown;

  /// No description provided for @transferRetryEstimate.
  ///
  /// In en, this message translates to:
  /// **'Retry size estimate'**
  String get transferRetryEstimate;

  /// No description provided for @recoveryProtectionLabel.
  ///
  /// In en, this message translates to:
  /// **'Recovery certificate protection'**
  String get recoveryProtectionLabel;

  /// No description provided for @recoveryProtectionCode.
  ///
  /// In en, this message translates to:
  /// **'Separate random recovery code (recommended)'**
  String get recoveryProtectionCode;

  /// No description provided for @recoveryProtectionPassword.
  ///
  /// In en, this message translates to:
  /// **'My own password'**
  String get recoveryProtectionPassword;

  /// No description provided for @recoveryProtectionFile.
  ///
  /// In en, this message translates to:
  /// **'File only — no password'**
  String get recoveryProtectionFile;

  /// No description provided for @recoveryPasswordHint.
  ///
  /// In en, this message translates to:
  /// **'Use a long, unique password (at least 12 characters). Argon2id makes each guess expensive, but a weak password can still be guessed offline.'**
  String get recoveryPasswordHint;

  /// No description provided for @recoveryPasswordConfirm.
  ///
  /// In en, this message translates to:
  /// **'Repeat the certificate password'**
  String get recoveryPasswordConfirm;

  /// No description provided for @recoveryFileOnlyRisk.
  ///
  /// In en, this message translates to:
  /// **'Anyone who obtains this file can take control of this identity. Keep it in a trusted location or encrypted storage.'**
  String get recoveryFileOnlyRisk;

  /// No description provided for @recoveryFileOnlyAccept.
  ///
  /// In en, this message translates to:
  /// **'I understand that the file alone grants access to my identity.'**
  String get recoveryFileOnlyAccept;

  /// No description provided for @recoveryReissueWarning.
  ///
  /// In en, this message translates to:
  /// **'Reissuing the certificate does not revoke previous copies. An old certificate and its secret still recover the same identity.'**
  String get recoveryReissueWarning;

  /// No description provided for @recoveryApplyProtection.
  ///
  /// In en, this message translates to:
  /// **'Apply protection'**
  String get recoveryApplyProtection;

  /// No description provided for @recoveryPasswordLabel.
  ///
  /// In en, this message translates to:
  /// **'Certificate password'**
  String get recoveryPasswordLabel;

  /// No description provided for @recoveryPasswordSaved.
  ///
  /// In en, this message translates to:
  /// **'Keep this password separately from the certificate. It cannot be reset.'**
  String get recoveryPasswordSaved;

  /// No description provided for @recoveryFileOnlySaved.
  ///
  /// In en, this message translates to:
  /// **'This file alone is sufficient to recover the identity.'**
  String get recoveryFileOnlySaved;

  /// No description provided for @recoveryArchiveFileOnly.
  ///
  /// In en, this message translates to:
  /// **'The archive includes a file-only recovery credential. Keep the archive protected.'**
  String get recoveryArchiveFileOnly;

  /// No description provided for @mediaMusicArtist.
  ///
  /// In en, this message translates to:
  /// **'Artist'**
  String get mediaMusicArtist;

  /// No description provided for @mediaMusicAlbum.
  ///
  /// In en, this message translates to:
  /// **'Album'**
  String get mediaMusicAlbum;

  /// No description provided for @mediaMusicGenre.
  ///
  /// In en, this message translates to:
  /// **'Genre'**
  String get mediaMusicGenre;

  /// No description provided for @mediaMusicIndexTags.
  ///
  /// In en, this message translates to:
  /// **'Read tags from available music'**
  String get mediaMusicIndexTags;

  /// No description provided for @mediaMusicAllTracks.
  ///
  /// In en, this message translates to:
  /// **'All tracks'**
  String get mediaMusicAllTracks;

  /// No description provided for @mediaMusicTagged.
  ///
  /// In en, this message translates to:
  /// **'Music tags: {tagged} of {total} tracks. Only files already on this device were read.'**
  String mediaMusicTagged(int tagged, int total);

  /// No description provided for @mediaMusicTagLimit.
  ///
  /// In en, this message translates to:
  /// **'The music tag index is full. Playback and playlists remain available.'**
  String get mediaMusicTagLimit;

  /// No description provided for @mediaMinimizeMusic.
  ///
  /// In en, this message translates to:
  /// **'Minimize player'**
  String get mediaMinimizeMusic;

  /// No description provided for @mediaExpandMusic.
  ///
  /// In en, this message translates to:
  /// **'Open player'**
  String get mediaExpandMusic;

  /// No description provided for @mediaCloseMusic.
  ///
  /// In en, this message translates to:
  /// **'Stop and close player'**
  String get mediaCloseMusic;

  /// No description provided for @mediaPause.
  ///
  /// In en, this message translates to:
  /// **'Pause'**
  String get mediaPause;

  /// No description provided for @mediaEmbeddedSubtitles.
  ///
  /// In en, this message translates to:
  /// **'Embedded subtitles'**
  String get mediaEmbeddedSubtitles;

  /// No description provided for @mediaBackgroundMusic.
  ///
  /// In en, this message translates to:
  /// **'Continue music in background'**
  String get mediaBackgroundMusic;

  /// No description provided for @mediaBackgroundMusicBody.
  ///
  /// In en, this message translates to:
  /// **'If the OS permits, music keeps playing when you minimize the app or turn off the screen. Locking or changing the xVeil identity always stops it.'**
  String get mediaBackgroundMusicBody;

  /// No description provided for @rendezvousTitle.
  ///
  /// In en, this message translates to:
  /// **'Network name and meeting-point key'**
  String get rendezvousTitle;

  /// No description provided for @rendezvousName.
  ///
  /// In en, this message translates to:
  /// **'Network name'**
  String get rendezvousName;

  /// No description provided for @rendezvousNameHint.
  ///
  /// In en, this message translates to:
  /// **'Empty uses this build’s network.'**
  String get rendezvousNameHint;

  /// No description provided for @rendezvousKey.
  ///
  /// In en, this message translates to:
  /// **'Meeting-point key'**
  String get rendezvousKey;

  /// No description provided for @rendezvousKeyHint.
  ///
  /// In en, this message translates to:
  /// **'Empty uses the common point for this name.'**
  String get rendezvousKeyHint;

  /// No description provided for @rendezvousKeyEmpty.
  ///
  /// In en, this message translates to:
  /// **'Key: empty'**
  String get rendezvousKeyEmpty;

  /// No description provided for @rendezvousKeySet.
  ///
  /// In en, this message translates to:
  /// **'Key: set'**
  String get rendezvousKeySet;

  /// No description provided for @rendezvousExplain.
  ///
  /// In en, this message translates to:
  /// **'The name and optional key select public BitTorrent DHT and Nostr meeting points. They do not authorize access or separate an already connected network. Known nodes and other enabled discovery methods remain available.'**
  String get rendezvousExplain;

  /// No description provided for @rendezvousInvalidName.
  ///
  /// In en, this message translates to:
  /// **'Use 1–64 lowercase Latin letters, digits or hyphens; start with a letter, no trailing hyphen. Reserved names must match this build.'**
  String get rendezvousInvalidName;

  /// No description provided for @rendezvousInvalidKey.
  ///
  /// In en, this message translates to:
  /// **'The key must fit in 256 UTF-8 bytes.'**
  String get rendezvousInvalidKey;

  /// No description provided for @rendezvousSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not save the meeting-point settings.'**
  String get rendezvousSaveFailed;

  /// No description provided for @rendezvousReadFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not read the saved meeting point. Public discovery is not enabled on a guess.'**
  String get rendezvousReadFailed;

  /// In-place restore of the current identity from its recovery certificate.
  ///
  /// In en, this message translates to:
  /// **'Restore'**
  String get identityRestoreAction;

  /// In-place restore of the current identity from its recovery certificate.
  ///
  /// In en, this message translates to:
  /// **'Restore this identity'**
  String get identityRestoreTitle;

  /// In-place restore of the current identity from its recovery certificate.
  ///
  /// In en, this message translates to:
  /// **'This identity holds a recovery certificate but no key material, so its node will not start under an address anyone knows. Choose the certificate and enter its recovery code; the identity comes back at the same address.'**
  String get identityRestoreBody;

  /// In-place restore of the current identity from its recovery certificate.
  ///
  /// In en, this message translates to:
  /// **'The certificate or its code did not open this identity.'**
  String get identityRestoreFailed;
}

class _AppL10nDelegate extends LocalizationsDelegate<AppL10n> {
  const _AppL10nDelegate();

  @override
  Future<AppL10n> load(Locale locale) {
    return SynchronousFuture<AppL10n>(lookupAppL10n(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['en', 'es', 'ru'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppL10nDelegate old) => false;
}

AppL10n lookupAppL10n(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppL10nEn();
    case 'es':
      return AppL10nEs();
    case 'ru':
      return AppL10nRu();
  }

  throw FlutterError(
    'AppL10n.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
