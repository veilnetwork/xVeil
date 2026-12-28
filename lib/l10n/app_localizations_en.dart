// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppL10nEn extends AppL10n {
  AppL10nEn([String locale = 'en']) : super(locale);

  @override
  String get loginHint =>
      'Create your first identity or restore an existing one';

  @override
  String get linkAutoHint =>
      'Discovery nodes will see this device’s network address.';

  @override
  String get linkManualHint =>
      'To connect over the internet, add a node on the next screen.';

  @override
  String get linkSetupTitle => 'Set up this device';

  @override
  String get loginPattern => 'Pattern';

  @override
  String get loginBio => 'Biometrics';

  @override
  String get loginClear => 'Clear';

  @override
  String get loginShow => 'Show password';

  @override
  String get loginHide => 'Hide password';

  @override
  String get loginSetup => 'Create or restore';

  @override
  String get loginSlow => 'Startup is taking longer than usual…';

  @override
  String get loginAuto => 'Find network automatically';

  @override
  String get loginOwn => 'Use only my nodes';

  @override
  String loginStage(int step) {
    return 'Step $step of 3';
  }

  @override
  String get appName => 'xVeil';

  @override
  String get actionContinue => 'Continue';

  @override
  String get actionBack => 'Back';

  @override
  String get actionCancel => 'Cancel';

  @override
  String get actionDone => 'Done';

  @override
  String get actionCopy => 'Copy';

  @override
  String get actionRemove => 'Remove';

  @override
  String get preparingTitle => 'Setting up your node';

  @override
  String get preparingBody =>
      'Provisioning your identity on this device. This can take a little while — please wait.';

  @override
  String get preparingFirstRunTitle => 'Creating this identity';

  @override
  String get preparingFirstRunBody =>
      'A one-time setup — a proof-of-work that makes the identity hard to forge. Seconds on a computer; on a phone, several minutes or more. It only runs the first time — switching to it later is instant.';

  @override
  String get preparingUnlockTitle => 'Opening your container';

  @override
  String get preparingUnlockBody =>
      'Deriving your key and decrypting on this device — this is deliberately slow to resist guessing. Please wait a moment.';

  @override
  String get onboardWelcomeTitle => 'Welcome to xVeil';

  @override
  String get onboardWelcomeBody =>
      'A decentralized, censorship-resistant messenger. No phone number. No central server. Your identity and your messages stay with you.';

  @override
  String get onboardCreateIdentity => 'Create a new identity';

  @override
  String get onboardCreateIdentitySub =>
      'Generate a fresh sovereign key on this device';

  @override
  String get onboardNoRecoveryPhrase =>
      'This device could not produce a recovery phrase, so no identity was created. Without one, an identity could never be restored — try again, or restore an existing identity instead.';

  @override
  String get onboardRestoreIdentity => 'Restore an identity';

  @override
  String get onboardRestoreIdentitySub =>
      'With the recovery certificate you saved for it';

  @override
  String get onboardRestoreBody =>
      'Choose a certificate file or paste its contents.';

  @override
  String get onboardLinkDevice => 'Link to a device you already use';

  @override
  String get onboardLinkDeviceSub =>
      'No recovery phrase needed — approve this device from the one you already have';

  @override
  String get onboardLinkDeviceBody =>
      'This device gets a temporary identity of its own so it can reach the network. Once you approve it from your existing device, it joins your identity and the temporary one stops mattering. Keep your recovery phrase where it is — you will not be asked for it here.';

  @override
  String get onboardSetupFailed =>
      'Could not create the encrypted container. Check that there is free space on the device and try again.';

  @override
  String get sshConfirmHostTitle => 'Is this the right server?';

  @override
  String sshConfirmHostBody(Object host) {
    return 'This is the first connection to $host, so there is nothing to compare its identity against yet. Check the fingerprint below against the one the server shows — on the server itself, not over this connection. If they differ, someone is sitting between you and it.';
  }

  @override
  String get sshConfirmHostHint =>
      'Run this on the server: ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub';

  @override
  String get sshConfirmHostAccept => 'It matches, continue';

  @override
  String get sshHostNotConfirmed =>
      'Connection cancelled: the server identity was not confirmed.';

  @override
  String get storageUnavailableTitle => 'Secure storage is unavailable';

  @override
  String get storageUnavailableBody =>
      'xVeil could not load the component that encrypts everything it stores. It will not start without it: continuing would mean a password that protects nothing and data that disappears when the app closes.';

  @override
  String get storageUnavailableAction =>
      'This build is damaged or incomplete. Install xVeil again from the release page. Nothing that was already stored on this device has been touched.';

  @override
  String get startupFailedTitle => 'xVeil could not start';

  @override
  String get startupFailedAction =>
      'Close xVeil and open it again. If the error returns, include the diagnostic report when asking for help.';

  @override
  String get startupPreferencesBusy =>
      'The settings file is in use. Wait a moment, then try again.';

  @override
  String get startupPreferencesFormatFailed =>
      'The profile settings are damaged or use an unsupported format. The original file was preserved.';

  @override
  String get startupPreferencesUnsafeAncestor =>
      'xVeil could not open the profile settings because a folder on the path failed the security check.';

  @override
  String get startupPreferencesAncestorNotDirectory =>
      'xVeil could not open the profile settings because an item on the path is not a folder.';

  @override
  String get startupPreferencesAncestorOwner =>
      'xVeil could not open the profile settings because a folder on the path has an owner the app does not trust.';

  @override
  String get startupPreferencesAncestorPermissions =>
      'xVeil could not open the profile settings. The permissions on a folder along the path include a grant that lets another account or group modify it.';

  @override
  String startupPreferencesAncestorDepth(int depth) {
    return 'The check failed at folder level $depth, where 0 is the folder where the check began.';
  }

  @override
  String get startupAclWarningTitle => 'Review access permissions';

  @override
  String get startupAclWarningRisk =>
      'Other accounts have permissions on the folders listed below. Write or delete access can let them alter or replace stored data. Access to each file also depends on its own permissions.';

  @override
  String get startupAclFileWarningRisk =>
      'Other accounts may have access to this file under the permissions shown below.';

  @override
  String startupAclGrant(String account, String rights) {
    return '$account — $rights';
  }

  @override
  String startupAclOwner(String account) {
    return 'Owner $account can change permissions';
  }

  @override
  String get startupAclEveryone => 'Other users';

  @override
  String get startupAclDetails => 'Extended ACL';

  @override
  String get startupAclRead => 'read or list';

  @override
  String get startupAclWrite => 'write';

  @override
  String get startupAclExecute => 'execute or traverse';

  @override
  String get startupAclDelete => 'delete or rename';

  @override
  String get startupAclDeleteChildren => 'delete contents';

  @override
  String get startupAclChangePermissions => 'change permissions';

  @override
  String get startupAclChangeOwner => 'change owner';

  @override
  String get startupAclFullControl => 'full control';

  @override
  String get startupAclOther => 'other access';

  @override
  String get startupRuntimeDirectoryFailed =>
      'xVeil needs a protected folder for the files that control its network connection. You can open your local data without network access, choose a folder on a local drive, or ask your administrator for help.';

  @override
  String get startupRuntimeConsentTitle =>
      'Review access to network control files';

  @override
  String get startupRuntimeConsentRisk =>
      'Other accounts can modify the folders shown below. This can let them replace or interfere with the files that control your connection. xVeil can start the node if you accept this risk.';

  @override
  String get startupRuntimeConsentScope =>
      'Your choice applies to this location and the permissions shown. xVeil may leave temporary files behind if it cannot safely remove them.';

  @override
  String get startupRuntimeConsentOnce => 'Start node until restart';

  @override
  String get startupRuntimeConsentRemember =>
      'Start node and remember my choice';

  @override
  String get startupAcceptedAccessTitle => 'Accepted access warnings';

  @override
  String get startupRuntimeChecking =>
      'Checking access to the network control folders…';

  @override
  String get startupRuntimeStillBlocked =>
      'Check complete. A protected folder is still needed to connect to the network.';

  @override
  String get startupRuntimeOpenOffline => 'Open without network';

  @override
  String get startupRuntimeChooseFolder => 'Choose a different folder';

  @override
  String get startupRuntimePickerFailed =>
      'Could not open the folder chooser. Try again.';

  @override
  String get startupRuntimeInvalidPath =>
      'This path does not identify a supported local folder.';

  @override
  String get startupRuntimeUnsafeAncestor =>
      'The owner or access rights allow changes to this folder or its contents by another account.';

  @override
  String get startupRuntimeInsufficientPrivacy =>
      'xVeil needs a folder owned by your account with private access.';

  @override
  String get startupRuntimeNameExhausted =>
      'All temporary folder names are in use here. Choose another folder or try again later.';

  @override
  String get startupRuntimeCannotWrite =>
      'xVeil could not create or write its private subfolder here. Check your account’s write access and available disk space.';

  @override
  String get startupRuntimeCannotVerify =>
      'Windows could not provide the folder information xVeil needs to verify access.';

  @override
  String get preferencesStagingAccessRefused =>
      'xVeil could not verify private access to its temporary or lock file. Check the folder’s inherited permissions before saving again.';

  @override
  String get preferencesAccessPolicyNotPreserved =>
      'xVeil could not save the settings while preserving the file’s owner or access permissions. Review the file’s access settings or ask your administrator.';

  @override
  String get profileAclContinueOnce => 'Continue once';

  @override
  String get profileAclRememberChoice => 'Continue and remember my choice';

  @override
  String get profileAclResetTitle => 'Forget saved permission decisions';

  @override
  String get profileAclResetHint =>
      'Applies to all xVeil profiles for this system account.';

  @override
  String get profileAclResetConfirm =>
      'Remove remembered choices for all profiles in this system account? xVeil will check the permissions again after restart.';

  @override
  String get profileAclResetDone =>
      'Saved permission decisions cleared. Restart xVeil to check permissions again.';

  @override
  String get profileAclResetFailed =>
      'xVeil could not clear all saved permission decisions. Check access to your system account’s secure storage.';

  @override
  String get startupAclCorrectionHint =>
      'Check access in the properties of the files or folders or ask your system administrator. Your choice applies to each listed item and its current permissions.';

  @override
  String get startupAclInvalidPath =>
      'The profile path is invalid or points outside a local drive. Check the configured profile location.';

  @override
  String get startupAclAccessDenied =>
      'The operating system denied access to part of the profile path. Check whether your account has access or ask your administrator.';

  @override
  String get startupAclLinkedPath =>
      'The profile path passes through a link or a Windows junction. Check the configured profile location.';

  @override
  String get startupAclExpectedFolder =>
      'An item in the profile path occupies the place where xVeil expects a folder. Check the profile location.';

  @override
  String get startupAclExpectedFile =>
      'A folder occupies the place where xVeil expects the settings file. Check the profile location.';

  @override
  String get startupAclInsufficientPrivacy =>
      'xVeil could not verify the required ownership or permissions for the profile. Review them in your system settings or ask your administrator.';

  @override
  String get startupAclPathChanged =>
      'A file or folder changed while xVeil was opening it. Close other apps using the profile and reopen xVeil.';

  @override
  String get startupAclFilesystemUnavailable =>
      'xVeil could not open or read part of the profile path. Check the drive and your account’s access.';

  @override
  String get startupAclLockInvalid =>
      'The profile coordination file is invalid. Close other instances of xVeil. If the problem persists, copy a report for your administrator.';

  @override
  String get startupAclStorageRoleUnavailable =>
      'xVeil could not open the profile’s storage records. Check that the storage drive is available and copy a report if the problem persists.';

  @override
  String get startupProfileChoiceUnreadable =>
      'xVeil could not read the saved profile choice. Check the drive and your account’s access, then reopen xVeil.';

  @override
  String get startupProfileChoiceInvalid =>
      'The saved profile choice contains an invalid profile name. Select an existing profile at launch or ask your administrator to correct the saved choice.';

  @override
  String get startupAclApprovalFailed =>
      'Could not save your choice. You can try again or close xVeil.';

  @override
  String get startupAclClose => 'Do not start';

  @override
  String get startupAclContinueOnce => 'Start and allow until restart';

  @override
  String get startupAclRemember => 'Start and remember my choice';

  @override
  String get startupAclRecheck => 'Check permissions again';

  @override
  String get startupRetry => 'Try again';

  @override
  String get storageTitle => 'How should we store your data?';

  @override
  String get storageHiddenTitle => 'Hidden space';

  @override
  String get storageHiddenBody =>
      'Your chats and keys live in a deniable encrypted container. An adversary who seizes your device cannot prove the data even exists.';

  @override
  String get storagePlainTitle => 'Plain storage';

  @override
  String get storagePlainBody =>
      'Faster to set up, but the existence of your data is visible to anyone who inspects the device.';

  @override
  String get storagePlainWarning =>
      'Not recommended for high-risk users. Choose this only if deniability is not a concern for you.';

  @override
  String get lockPasswordHint => 'Enter your password';

  @override
  String get lockUnlock => 'Unlock';

  @override
  String get lockWrong => 'Wrong password';

  @override
  String get lockStorageBusy =>
      'Storage is busy. Try again. If it persists, quit xVeil completely and reopen it.';

  @override
  String get lockStorageOpenFailed =>
      'Could not open storage. Try again. If it persists, save a diagnostic report.';

  @override
  String get lockTeardownIncomplete =>
      'This lock did not finish: a node or VPN tunnel may still be running until the app is fully closed. Quit and reopen the app to be sure.';

  @override
  String get lockNotificationClearIncomplete =>
      'Some system notifications may still be visible. You can dismiss any remaining notifications from xVeil manually.';

  @override
  String get lockWipe => 'Clear all data';

  @override
  String get lockWipeBody =>
      'This permanently deletes the container and EVERY identity inside it — including any hidden or decoy ones. This cannot be undone: without the container the data is unrecoverable, even with the right password.';

  @override
  String get profileWipeBody =>
      'This permanently deletes all identities in this profile, including hidden, encrypted and unencrypted storage, along with their data, settings, saved sign-in and downloaded models. Other profiles and external folders are preserved.';

  @override
  String get lockWipeTypePrompt =>
      'To confirm permanent deletion, type this phrase exactly:';

  @override
  String get lockWipePhrase => 'I understand the consequences';

  @override
  String get lockWipeConfirm => 'Delete forever';

  @override
  String get lockWipeLeftTitle => 'Some of it is still on this device';

  @override
  String get lockWipeLeftContainer =>
      'The container could not be deleted and is still on this device.';

  @override
  String get lockWipeLeftFiles =>
      'The large files kept beside the container could not be deleted and are still on this device.';

  @override
  String get lockWipeLeftBoth =>
      'Neither the container nor the large files kept beside it could be deleted, and both are still on this device.';

  @override
  String get lockWipeLeftSpeechModel =>
      'The downloaded speech model could not be deleted and is still on this device.';

  @override
  String get lockWipeLeftRewrite =>
      'Temporary copies of the container could not be deleted.';

  @override
  String get lockWipeLeftRewriteUnknown =>
      'Could not check whether temporary copies of the container remain.';

  @override
  String get lockWipeLeftSpeechModelUnknown =>
      'The speech model could not be checked — this device did not answer where it is stored.';

  @override
  String get lockWipeLeftTranslationsUnknown =>
      'The translation models could not be checked — this device did not answer where they are stored.';

  @override
  String get lockWipeLeftNetwork =>
      'The network side did not confirm it stopped — the tunnel or the node may still be running until this app is closed.';

  @override
  String get lockWipeLeftTranslations =>
      'The downloaded translation languages could not be deleted, and their names are still on this device.';

  @override
  String get lockWipeLeftRest =>
      'Everything else was destroyed. Try again — if it keeps failing, something else on this computer is holding on to it, such as a backup tool or a read-only disk.';

  @override
  String get lockWipeMissingPlan =>
      'xVeil could not find the deletion plan and cannot resume this attempt. Some data may remain on this device. Quit xVeil completely and reopen it. If the profile is available, check it and confirm deletion again.';

  @override
  String get lockWipeStopped =>
      'The deletion stopped partway through, so some of your data may still be on this device. Try again.';

  @override
  String get lockWipeRetry => 'Try again';

  @override
  String get navChats => 'Chats';

  @override
  String get navCommunities => 'Communities';

  @override
  String get navFeed => 'Feed';

  @override
  String get navNetwork => 'Network';

  @override
  String get navHelp => 'Help';

  @override
  String get helpIntro =>
      'Short answers to the questions this app raises. Nothing here needs any technical knowledge.';

  @override
  String get helpWhatTitle => 'What is this?';

  @override
  String get helpWhatBody =>
      'A messenger with no company behind it. There is no server that keeps your messages, no account, and nobody asked for your phone number or your email — because there is nowhere to send them.\n\nYour messages travel straight to the person you are writing to, or are passed along by other people\'s copies of this app until they arrive. They are locked on your device and unlocked on theirs, and nobody in between can read them.\n\nThat has one consequence worth knowing up front: since nobody is keeping anything for you, nobody can give it back to you either. What is on your devices is what exists.';

  @override
  String get helpIdentityTitle => 'Who am I here?';

  @override
  String get helpIdentityBody =>
      'When you first started the app it made you an identity — a long string of characters that is your address in this network. You can give it a name for yourself; other people see the name they gave you.\n\nYou also chose a password. It does not unlock an account somewhere: it unlocks the storage on THIS device. Nobody can reset it, because nobody else has it.\n\nIf you were offered a recovery phrase, write it on paper and keep it somewhere safe. It is the only way to be the same person again on a new device.';

  @override
  String get helpContactsTitle => 'How do I add somebody?';

  @override
  String get helpContactsBody =>
      'Menu → Add contact. You get a link (and a QR code). Send it to the person any way you like — another messenger, a photo of the screen, a note on paper.\n\nWhen they open it, they can write to you. You will see the request and decide whether to accept.\n\nA link is an invitation, not a phone number: you can make a new one whenever you like, and an old one you never used harms nothing.';

  @override
  String get helpOfflineTitle =>
      'It says offline, or nothing is being delivered';

  @override
  String get helpOfflineBody =>
      'The app needs at least one other node to reach the rest of the network. If it finds none, a grey strip appears at the top and your messages wait — they are not lost, and they go out as soon as there is a route.\n\nThe usual reasons:\n\n• You are on a network that blocks a lot — hotel or corporate Wi-Fi. Mobile data usually works.\n• Your phone put the app to sleep. Open it and give it a moment.\n• You switched off the shared entry nodes and have not added any of your own. Then the strip says so in red, and Network is where you turn them back on.\n\nThe person you are writing to also has to be reachable at some point. A message to somebody whose phone is off waits for them.';

  @override
  String get helpCallsTitle => 'Calls';

  @override
  String get helpCallsBody =>
      'Voice and video, in the same window as the chat. Both sides need to be online at the same time — there is nothing in between to hold a call for later.\n\nA call that nobody answered leaves a line in the conversation, so you can see somebody tried.\n\nIf a call will not connect, it is almost always the same reason as messages not arriving: no route to the other side right now.';

  @override
  String get helpFilesTitle => 'Files and shared folders';

  @override
  String get helpFilesBody =>
      'You can send a file in a chat like a message. Large ones travel in pieces and continue where they left off, so a lost connection is not a lost file.\n\nA shared folder is a folder on YOUR device that you let particular people read. There is no cloud behind it: while your device is off, nobody can fetch anything from it.\n\nA link to a folder can be withdrawn. After that it stops working, even for somebody who saved it.';

  @override
  String get helpIdentitiesTitle => 'Several identities, several devices';

  @override
  String get helpIdentitiesBody =>
      'You can have more than one identity in the app — separate names, separate contacts, separate storage. They do not know about each other, and nobody can tell from the outside that they belong to one person.\n\nYou can also link a second device to the same identity: a phone and a computer, say. They pass messages to each other so both are up to date.\n\nSwitching identity switches everything at once — chats, files, settings. Look at the name at the top if you are unsure which one you are writing from.';

  @override
  String get helpPrivacyTitle => 'What the privacy settings actually do';

  @override
  String get helpPrivacyBody =>
      'Anonymous routing sends your traffic through several other nodes, so the person you are writing to does not learn your address and neither does anybody watching. It is slower. There is a strip at the top of the screen when it is on.\n\nDirect connection (P2P) is the opposite trade: fast, and the other side learns your address. It is per contact and per identity.\n\nDisappearing messages remove a message from both sides after the time you set. It is a convenience, not a guarantee: somebody who wants to keep what you sent can always photograph the screen.';

  @override
  String get helpLossTitle => 'If you lose the device or forget the password';

  @override
  String get helpLossBody =>
      'There is no recovery. Not by us, not by anybody — the password is not stored anywhere and there is no account to reset.\n\nWhat protects you is preparation: write the recovery phrase on paper, and link a second device while you still can. A second device holds the same identity, so losing one is an inconvenience rather than an ending.\n\nThis is the price of the thing that makes the app worth using: if we could give your messages back to you, we could give them to somebody else too.';

  @override
  String get helpStuckTitle => 'Something is not working';

  @override
  String get helpStuckBody =>
      'Start with Network. It says in words whether the node is running, how many other nodes you are connected to, and what is wrong if something is.\n\nIf there are zero nodes, look at the strip at the top of the screen — it says whether nothing was found or whether the way in is switched off.\n\nIf a message will not go out, it is waiting rather than lost. It leaves when a route appears.';

  @override
  String get helpGoNetwork =>
      'Whether the node is running, and who you are connected to';

  @override
  String get helpGoSettings =>
      'Passwords, privacy, notifications and appearance';

  @override
  String get navSettings => 'Settings';

  @override
  String get navCalls => 'Calls';

  @override
  String get callLogEmpty => 'No calls yet';

  @override
  String get callLogLoadFailed => 'Could not load call history';

  @override
  String get callLogEmptyHint =>
      'Calls you make and receive on any of your devices will appear here';

  @override
  String get callOutcomeMissed => 'Missed';

  @override
  String get callKindVoice => 'Voice call';

  @override
  String get callKindVideo => 'Video call';

  @override
  String get callOutcomeCompleted => 'Call,';

  @override
  String get callOutcomeAnsweredElsewhere => 'Answered on another device';

  @override
  String get callOutcomeDeclined => 'Declined';

  @override
  String get callOutcomeCancelled => 'Cancelled';

  @override
  String get callOutcomeBusy => 'Busy';

  @override
  String get callOutcomeFailed => 'Failed';

  @override
  String get spaceCreateTitle => 'New community';

  @override
  String get spaceCreateAction => 'Create';

  @override
  String get spaceNameHint => 'Community name';

  @override
  String get spaceDescriptionLabel => 'Description';

  @override
  String get spaceDescriptionHint => 'What this community is for';

  @override
  String get spaceDescriptionEditTitle => 'Edit description';

  @override
  String get spaceProfileMediaTitle => 'Community images';

  @override
  String get spaceProfileMediaEmpty => 'No avatar or cover yet';

  @override
  String get spaceProfileMediaSet => 'Avatar and cover are shared with members';

  @override
  String get spaceAvatarChange => 'Change avatar';

  @override
  String get spaceCoverChange => 'Change cover';

  @override
  String get spaceProfileMediaClear => 'Remove images';

  @override
  String get spaceDescriptionSave => 'Save description';

  @override
  String get spaceVisibilityLabel => 'Visibility';

  @override
  String get spaceVisibilityPublic => 'Public';

  @override
  String get spaceVisibilityPrivate => 'Private';

  @override
  String get spaceVisibilitySecret => 'Secret';

  @override
  String get spaceVisibilityPublicHint => 'Posts can be shared publicly.';

  @override
  String get spaceSearchListing => 'List in public search';

  @override
  String get spaceSearchConsent =>
      'Other nodes can share the profile, public feed and a link to join without approval. You cannot change this setting after creation.';

  @override
  String get spaceActionAppointed => 'Appointed a successor';

  @override
  String get spaceActionRevoked => 'Revoked the appointment';

  @override
  String get spaceActionApproved => 'Approved succession';

  @override
  String get spaceContinuity => 'Community continuity';

  @override
  String get spaceSuccessionHint =>
      'Both trusted members must approve before the successor takes ownership. They can do this even while the owner is online. In public search, proof of transfer includes signer IDs and control log references.';

  @override
  String get spaceSuccessor => 'Successor';

  @override
  String get spaceWitness => 'Trusted member';

  @override
  String get spaceAppoint => 'Appoint successor';

  @override
  String get spaceCancelPlan => 'Revoke appointment';

  @override
  String get spaceApprovePlan => 'Approve transfer';

  @override
  String get spaceClaimPlan => 'Take ownership';

  @override
  String get spaceFork => 'Create continuation';

  @override
  String get spaceForkHint =>
      'Create a separate private community with a link to the original. Members, messages and files stay in the original.';

  @override
  String get spaceOrigin => 'Original community';

  @override
  String get spacePlanMissing =>
      'No successor appointed. The owner needs three other members to set up succession.';

  @override
  String get spaceChannelList => 'List channel in search';

  @override
  String get spaceChannelUnlist => 'Remove channel from search';

  @override
  String get spaceChannelListHint =>
      'Anyone can find the community by this channel name. Subscribers and members may share up to 8 signed names. Channel messages remain members-only.';

  @override
  String get spaceChannelUnlistHint =>
      'This device will publish a withdrawal. Other nodes may continue sharing the old listing for up to seven days.';

  @override
  String get spaceChannelListingFailed =>
      'Channel created. Could not save the search setting. Check the name and the 8-channel limit.';

  @override
  String get spaceChannelListed =>
      'The channel name will appear once the listing spreads.';

  @override
  String get spaceChannelUnlisted => 'This device stopped listing the name.';

  @override
  String spaceChannelMatches(String names) {
    return 'Matching channels — $names. Join the community to read them.';
  }

  @override
  String get spaceSingleSource =>
      'One source. The feed may be unavailable while it is offline.';

  @override
  String get spaceSearchEnabled =>
      'Search is on. Use a channel’s menu to list its name.';

  @override
  String get spaceSearchDisabled =>
      'Search was disabled at creation. Share a link or invitation.';

  @override
  String get spaceVisibilityPrivateHint =>
      'Membership is by invitation and community content is encrypted for current members.';

  @override
  String get spaceVisibilitySecretHint =>
      'Invitations hide the community name; content is encrypted and the community is never searchable.';

  @override
  String get spaceEmpty => 'No communities yet';

  @override
  String get spaceOperationFailed =>
      'Could not update the community. Check the network and try again.';

  @override
  String get spaceChannelsEmpty => 'No channels in this community';

  @override
  String get spaceChannelCreateTitle => 'New channel';

  @override
  String get spaceChannelNameHint => 'Channel name';

  @override
  String get spaceChannelDescriptionHint => 'Description (optional)';

  @override
  String get spaceChannelKind => 'Channel type';

  @override
  String get spaceChannelText => 'Text channel';

  @override
  String get spaceChannelVoice => 'Voice channel';

  @override
  String get spaceChannelCategory => 'Category';

  @override
  String get spaceChannelCategoryLabel => 'Place in category';

  @override
  String get spaceChannelNoCategory => 'Community root';

  @override
  String get spaceChannelAccess => 'Access';

  @override
  String get spaceChannelAccessSpace => 'All community members';

  @override
  String get spaceChannelAccessRestricted =>
      'Restricted · admins only initially';

  @override
  String get spaceChannelAccessSecret =>
      'Secret · admins only initially; NOT hidden yet — same protection as Restricted';

  @override
  String get spaceChannelHistory => 'History for new members';

  @override
  String get spaceChannelHistoryFromJoin => 'Only from the time they join';

  @override
  String get spaceChannelHistoryFull => 'Full channel history';

  @override
  String get spaceChannelHistorySinceNow => 'Messages from now on';

  @override
  String get spaceChannelManage => 'Manage channel';

  @override
  String get spaceChannelEdit => 'Edit channel';

  @override
  String get spaceChannelSave => 'Save channel';

  @override
  String get spaceChannelArchive => 'Archive channel';

  @override
  String get spaceChannelRestore => 'Restore channel';

  @override
  String get spaceChannelMakeDefault => 'Make default channel';

  @override
  String get spaceChannelArchived => 'Archived';

  @override
  String get spaceChannelArchiveCategoryBlocked =>
      'Move or archive the active channels in this category first.';

  @override
  String get spaceVoiceStartFailed =>
      'Could not start or join this voice session.';

  @override
  String get spacePostsTitle => 'Publications';

  @override
  String get spacePostsEmpty => 'No publications yet';

  @override
  String get spacePostCreateTitle => 'New publication';

  @override
  String get spacePostTitleHint => 'Title (optional)';

  @override
  String get spacePostBodyHint => 'Share an update with the community…';

  @override
  String get spacePostBlocks => 'Blocks';

  @override
  String get spacePostBlockParagraph => 'Paragraph';

  @override
  String get spacePostBlockHeading1 => 'Large heading';

  @override
  String get spacePostBlockHeading2 => 'Medium heading';

  @override
  String get spacePostBlockHeading3 => 'Small heading';

  @override
  String get spacePostBlockBulletList => 'Bulleted list';

  @override
  String get spacePostBlockOrderedList => 'Numbered list';

  @override
  String get spacePostBlockCode => 'Code block';

  @override
  String get spacePostBlockDivider => 'Divider';

  @override
  String get spacePostPreview => 'Preview publication';

  @override
  String get spacePostContinueEditing => 'Continue editing';

  @override
  String get spacePostPublish => 'Publish';

  @override
  String get spacePostDraftHint =>
      'Saved encrypted on this device. The draft is not shared until you publish it.';

  @override
  String get spacePostDraftWriteFailed =>
      'Could not save the draft on this device. Try again.';

  @override
  String get spacePostSubmitFailed =>
      'Could not save the publication. You can try again from this editor.';

  @override
  String get spacePostDraftCleanupFailed =>
      'The publication was saved, but its local draft could not be removed.';

  @override
  String get spacePostSchedule => 'Schedule';

  @override
  String get spacePostScheduleClear => 'Publish immediately instead';

  @override
  String get spacePostScheduleFuture => 'Choose a time in the future.';

  @override
  String get spacePostScheduleDeviceHint =>
      'Encrypted on this device and not shared before publication. If xVeil is closed or locked at that time, it will publish after the next unlock.';

  @override
  String get spacePostScheduledSuccess => 'Publication scheduled';

  @override
  String get spacePostScheduledPublications => 'Scheduled publications';

  @override
  String get spacePostScheduledFailed =>
      'Not published. Review it and retry or cancel.';

  @override
  String get spacePostScheduledReadFailed =>
      'Could not load scheduled publications.';

  @override
  String get spacePostPublishNow => 'Publish now';

  @override
  String get spacePostPublishedNow => 'Publication published';

  @override
  String get spacePostCancelSchedule => 'Cancel schedule';

  @override
  String get spacePostCancelScheduleTitle => 'Cancel scheduled publication?';

  @override
  String get spacePostCancelScheduleBody =>
      'The encrypted local copy of this scheduled publication will be removed.';

  @override
  String get spacePostScheduleCancelled => 'Scheduled publication cancelled';

  @override
  String get spacePostMediaAttach => 'Add media or file';

  @override
  String get spacePostMediaRejected => 'Some files couldn\'t be attached';

  @override
  String get spacePostRecordVoice => 'Record voice message';

  @override
  String get spacePostRecordShortVideo => 'Record short video';

  @override
  String get spacePostUseRecording => 'Use recording';

  @override
  String get spacePostEdit => 'Edit publication';

  @override
  String get spacePostEdited => 'Edited';

  @override
  String get spacePostPin => 'Pin';

  @override
  String get spacePostUnpin => 'Unpin';

  @override
  String get spacePostPinned => 'Pinned';

  @override
  String get spacePostCommentsTitle => 'Comments';

  @override
  String get spacePostCommentsOpen => 'Open comments';

  @override
  String get spacePostCommentsEmpty => 'No comments yet';

  @override
  String get spacePostCommentsEmptyHint =>
      'Start a discussion about this publication.';

  @override
  String spacePostCommentsCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count comments',
      one: '1 comment',
      zero: 'No comments',
    );
    return '$_temp0';
  }

  @override
  String get spacePostCommentHint => 'Write a comment…';

  @override
  String get spacePostCommentSend => 'Send comment';

  @override
  String get spacePostCommentReply => 'Reply';

  @override
  String get spacePostCommentEdit => 'Edit';

  @override
  String get spacePostCommentEditing => 'Editing comment';

  @override
  String get spacePostCommentCancelEdit => 'Cancel editing';

  @override
  String get spacePostCommentSaveEdit => 'Save changes';

  @override
  String get spacePostCommentEdited => 'edited';

  @override
  String get spacePostCommentEditFailed => 'Could not save the comment changes';

  @override
  String get spacePostCommentDelete => 'Delete';

  @override
  String get spacePostCommentDeleteTitle => 'Delete comment?';

  @override
  String get spacePostCommentDeleteBody =>
      'The comment will disappear for members and, if it was public, from the public feed. This cannot be undone.';

  @override
  String get spaceModerationDeleteComment => 'Remove comment';

  @override
  String get spacePostCommentBlockAuthor => 'Block author';

  @override
  String get spacePostCommentBlockAuthorTitle => 'Block this author?';

  @override
  String get spacePostCommentBlockAuthorBody =>
      'Their posts, comments, mentions and direct messages will be hidden on this identity. They will not be notified.';

  @override
  String get spacePostCommentParentUnavailable =>
      'Original comment deleted or hidden';

  @override
  String spacePostCommentReplyingTo(String author) {
    return 'Replying to $author';
  }

  @override
  String get spacePostCommentCancelReply => 'Cancel reply';

  @override
  String get spacePostCommentFailed => 'Could not publish this comment';

  @override
  String get spacePostCommentTooLong =>
      'The comment is too large to encrypt and send.';

  @override
  String get spacePostCommentReadOnly => 'This discussion is read-only.';

  @override
  String get spacePostCommentPublic => 'Visible in the public feed';

  @override
  String get spacePostCommentPublicHint =>
      'Creates a separate author-signed public copy. Non-members can read it.';

  @override
  String get spacePostPublicReaction => 'Add a public reaction';

  @override
  String get spacePostPublicDiscussionReadOnly =>
      'Only comments and reactions their authors explicitly made public are shown.';

  @override
  String get feedPinnedTitle => 'Pinned';

  @override
  String get feedRecentTitle => 'Recent';

  @override
  String get spacePostDelete => 'Delete publication';

  @override
  String get spacePostDeleteTitle => 'Delete this publication?';

  @override
  String get spacePostDeleteBody =>
      'A signed tombstone will remove it from the community feed on every synchronized member device. This cannot be undone.';

  @override
  String get spacePostTypePost => 'Post';

  @override
  String get spacePostTypeArticle => 'Article';

  @override
  String get spacePostTypeVideo => 'Video';

  @override
  String get spacePostTypeShortVideo => 'Short video';

  @override
  String get spacePostTypeAudio => 'Audio';

  @override
  String get spacePostTypeVoiceMessage => 'Voice message';

  @override
  String get spaceFeedEnable => 'Show this community in Feed';

  @override
  String get spaceFeedDisable => 'Hide this community from Feed';

  @override
  String get spaceSubscriptionSettings => 'Feed and notifications';

  @override
  String get spaceFeedSetting => 'Publications in the main Feed';

  @override
  String get spaceFeedSettingHint =>
      'This changes only your combined Feed; you remain a community member.';

  @override
  String get spaceNotificationsSetting => 'Publication notifications';

  @override
  String get spaceNotificationsSettingHint =>
      'Alert on this device when a new community publication arrives.';

  @override
  String get spacePublicReadOnly => 'Public subscription · read-only';

  @override
  String get spacePublicSnapshotStale =>
      'Showing the last verified snapshot. Refresh needs a reachable verified holder.';

  @override
  String get spacePublicUnsubscribe => 'Unsubscribe';

  @override
  String get spacePublicUnsubscribeConfirm =>
      'Remove this public subscription and its offline snapshot from this device?';

  @override
  String get spaceDiscoveryAction => 'Find public communities';

  @override
  String get spaceDiscoveryTitle => 'Find public communities';

  @override
  String get spaceDiscoveryHint =>
      'Community or channel name, or exact node_id';

  @override
  String get spaceDiscoveryIdle =>
      'Enter at least two characters of a community or channel name, or the exact community node_id.';

  @override
  String get spaceDiscoverySearching => 'Searching verified public communities';

  @override
  String spaceDiscoveryResults(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count verified communities',
      one: '1 verified community',
    );
    return '$_temp0';
  }

  @override
  String get spaceDiscoveryNoVerifiedResults =>
      'No matching public listings found.';

  @override
  String get spaceDiscoveryUnavailable =>
      'Public discovery is unavailable. Check the connection and try again.';

  @override
  String get spaceDiscoveryPartialQuorum =>
      'A matching announcement was found, but it does not yet have enough independent verified holders.';

  @override
  String spaceDiscoveryPosts(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count publications',
      one: '1 publication',
      zero: 'No publications',
    );
    return '$_temp0';
  }

  @override
  String spaceDiscoverySources(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count verified sources',
      one: '1 verified source',
    );
    return '$_temp0';
  }

  @override
  String get spacePublicSubscribe => 'Subscribe';

  @override
  String get spaceCommentNotificationsSetting => 'Discussion notifications';

  @override
  String get spaceCommentNotificationsSettingHint =>
      'Choose which new comments alert this device.';

  @override
  String get spaceCommentNotificationsAll => 'All comments';

  @override
  String get spaceCommentNotificationsReplies =>
      'Replies to me and comments on my posts';

  @override
  String get spaceCommentNotificationsNone => 'Off';

  @override
  String get spaceHideRecommendationsSetting =>
      'Do not recommend this community to me';

  @override
  String get spaceHideRecommendationsSettingHint =>
      'Keep this community out of recommendation surfaces on this device.';

  @override
  String get spaceSettingsTitle => 'Members and settings';

  @override
  String get spaceMembersTooltip => 'Members and settings';

  @override
  String get spaceChannelRotateKey => 'Replace the key';

  @override
  String get spaceChannelRotateKeyHint => 'Same members, new key from now on';

  @override
  String get spaceChannelRotateKeyDone => 'The channel has a new key';

  @override
  String get spaceRetentionTitle => 'History retention';

  @override
  String get spaceRetentionSafetyHint =>
      'Community policy and this device\'s local history are independent.';

  @override
  String get spaceRetentionGlobal => 'Community policy';

  @override
  String get spaceRetentionGlobalHint =>
      'Signed by the owner and enforced by every member.';

  @override
  String get spaceRetentionLocal => 'On this device';

  @override
  String get spaceRetentionLocalHint =>
      'Only hides local history; it never deletes content for other members.';

  @override
  String get spaceRetentionMediaOnly => 'Delete only media';

  @override
  String get spaceRetentionMediaOnlyHint =>
      'Keep message and publication text while expiring attachments after the selected period.';

  @override
  String get spaceRetentionMediaExpired =>
      'Media removed by the retention policy';

  @override
  String get spaceActiveTitle => 'Community is active';

  @override
  String get spaceActiveHint =>
      'Members can publish, write in channels, and join voice rooms.';

  @override
  String get spaceArchivedTitle => 'Community is archived';

  @override
  String get spaceArchivedHint =>
      'History remains readable, but messages, posts, reactions, voice rooms, and settings are read-only.';

  @override
  String get spaceDeletedTitle => 'Community is awaiting deletion';

  @override
  String get spaceDeletedHint =>
      'Content is hidden and all activity is stopped. The owner can restore the community until the recovery period ends.';

  @override
  String get spaceDeleteTitle => 'Delete community?';

  @override
  String get spaceDeleteConfirm =>
      'The community will be recoverable for 7 days. After that, encrypted local copies are purged in the background and old snapshots cannot restore them.';

  @override
  String get spaceDeleteAction => 'Delete community';

  @override
  String get spaceDeleteHint =>
      'Starts a 7-day recovery period before physical cleanup.';

  @override
  String spaceRecoveryUntil(String date) {
    return 'Recovery is available until $date';
  }

  @override
  String get spaceArchiveTitle => 'Archive community?';

  @override
  String get spaceArchiveConfirm =>
      'This creates an owner-signed boundary and makes the community read-only on every device. You can restore it later.';

  @override
  String get spaceArchiveAction => 'Archive';

  @override
  String get spaceRestoreTitle => 'Restore community?';

  @override
  String get spaceRestoreConfirm =>
      'New content will start in a fresh signed lifecycle epoch. Archived history remains available.';

  @override
  String get spaceRestoreAction => 'Restore';

  @override
  String spaceMembers(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count members',
      one: '1 member',
    );
    return '$_temp0';
  }

  @override
  String get spaceMemberAdd => 'Invite member';

  @override
  String get spaceNoContactsToAdd =>
      'All accepted contacts are already members';

  @override
  String get spaceInviteSent =>
      'Invitation sent. Membership and keys stay private until they accept.';

  @override
  String get spaceInvitesTitle => 'Invitations';

  @override
  String get spaceSecretInviteTitle => 'Secret community';

  @override
  String spaceInviteFrom(String peer) {
    return 'From $peer';
  }

  @override
  String get spaceInviteAccept => 'Accept';

  @override
  String get spaceInviteDecline => 'Decline';

  @override
  String get spaceInviteJoining => 'Accepted · waiting for verified membership';

  @override
  String get spaceJoinAction => 'Join with link';

  @override
  String get spaceJoinDialogTitle => 'Join a community';

  @override
  String get spaceJoinCodeHint => 'Paste an xveil://space link';

  @override
  String get spaceJoinSafetyHint =>
      'Public communities do not require approval. A community administrator must be online to complete the connection.';

  @override
  String get spaceJoinRequestSent =>
      'Connecting to the community. It will appear in your list automatically.';

  @override
  String get spaceJoinRequestsTitle => 'Community connections';

  @override
  String spaceJoinRequestFrom(String peer) {
    return '$peer is connecting';
  }

  @override
  String get spaceJoinRequestPending => 'Connecting to the community';

  @override
  String get spaceJoinRequestApproved => 'Receiving community data';

  @override
  String get spaceJoinRequestDeclined => 'Declined';

  @override
  String get spaceMembershipStatusTitle => 'Membership status';

  @override
  String get spaceMembershipPending => 'Membership pending';

  @override
  String get spaceMembershipActive => 'Active member';

  @override
  String get spaceMembershipSuspended => 'Membership suspended';

  @override
  String spaceMembershipSuspendedUntil(String until) {
    return 'Membership suspended until $until';
  }

  @override
  String get spaceMembershipLeft => 'No longer a member';

  @override
  String get spaceMembershipBanned => 'Membership banned';

  @override
  String get spaceJoinDismiss => 'Dismiss';

  @override
  String get spaceJoinRetry => 'Retry connection';

  @override
  String get spaceJoinLinkTitle => 'Public join link';

  @override
  String get spaceJoinLinkHint =>
      'Anyone with this link can join without approval. You can revoke it. An administrator must be online to complete the connection.';

  @override
  String get spaceJoinLinkCreate => 'Create link';

  @override
  String get spaceJoinLinkCopy => 'Copy link';

  @override
  String get spaceJoinLinkRevoke => 'Revoke link';

  @override
  String get spaceJoinLinkCopied => 'Join link copied';

  @override
  String get spaceJoinLinkRevoked => 'Join link revoked';

  @override
  String get spaceRecommendationsTitle => 'Recommendations';

  @override
  String get spaceRecommendationsHint =>
      'Create a signed public campaign. Members can then recommend this community only to contacts they explicitly select.';

  @override
  String get spaceRecommendationCreate => 'Create campaign';

  @override
  String get spaceRecommendationTextHint =>
      'What members may send with the community card';

  @override
  String get spaceRecommendationShare => 'Recommend community';

  @override
  String get spaceRecommendationSelectCampaign => 'Choose a campaign';

  @override
  String get spaceRecommendationSelectContact => 'Choose a recipient';

  @override
  String get spaceRecommendationRevoke => 'Revoke campaign';

  @override
  String get spaceRecommendationSent => 'Recommendation sent';

  @override
  String get spaceRecommendationDuplicate =>
      'This campaign was already sent to that contact';

  @override
  String get spaceRecommendationRateLimited =>
      'Recommendation limit reached. Try again later.';

  @override
  String get spaceRecommendationAlreadyMember =>
      'This contact is already a member';

  @override
  String get spaceRecommendationEmpty => 'No active recommendation campaigns';

  @override
  String get spaceRecommendationReceive => 'Community recommendations';

  @override
  String get spaceRecommendationReceiveHint =>
      'Allow accepted contacts to send community cards. Turning this off silently discards new recommendations.';

  @override
  String get spaceRecommendationPolicyEnabled =>
      'Allow community recommendations';

  @override
  String get spaceRecommendationPolicyDisabled =>
      'Community recommendations disabled';

  @override
  String get spaceRecommendationPolicyHint =>
      'Signed community-wide setting. Anti-spam limits remain fixed and cannot be weakened.';

  @override
  String get spaceRecommendationSentAuditTitle => 'Sent recommendations';

  @override
  String get spaceRecommendationSentAuditHint =>
      'Local encrypted audit. Revoke removes the selected card from both sides.';

  @override
  String get spaceRecommendationSentAuditEmpty =>
      'No recommendations sent from this device';

  @override
  String spaceRecommendationSentTo(String recipient) {
    return 'Sent to $recipient';
  }

  @override
  String get spaceRecommendationSentRevoked => 'revoked';

  @override
  String get spaceRecommendationSentRevoke => 'Revoke sent recommendation';

  @override
  String get spacePolicyAuditRecommendations => 'Recommendation policy';

  @override
  String get spaceRoleLabel => 'Community role';

  @override
  String get spaceRoleOwner => 'Owner';

  @override
  String get spaceRoleAdmin => 'Administrator';

  @override
  String get spaceRoleMember => 'Member';

  @override
  String get spaceAccessTitle => 'Roles and access';

  @override
  String get spaceAccessHint =>
      'Reusable permission sets, participant groups, and direct member roles. Every change is signed and audited.';

  @override
  String get spacePolicyAuditTitle => 'Policy audit';

  @override
  String get spacePolicyAuditHint =>
      'Signed access and retention changes. Entries cannot be edited or deleted.';

  @override
  String get spaceSealHistoryTitle => 'Settle early history';

  @override
  String get spaceSealHistoryHint =>
      'Vouch, as owner, for the operations this Space has already applied — so the ordering stops re-deciding them.';

  @override
  String get spaceSealHistoryConfirm =>
      'The control log is ordered without clocks, because a date can be set by whoever writes the row. Rows written before that ordering carry no link to the promotion that authorised them, so a moderator action can be re-read as unauthorised.\n\nSettling records your word, as owner, for everything this device has accepted up to now. It does not undo verdicts already reached here, and it grants nobody a new power: signatures, chains and withdrawn authority still apply. What it does is stop the question being asked again.';

  @override
  String get spaceSealHistoryAction => 'Settle';

  @override
  String get spaceSealHistoryDone => 'Early history settled.';

  @override
  String get spacePolicyAuditEmpty => 'No policy changes have been signed yet.';

  @override
  String get spacePolicyAuditAccess => 'Access policy';

  @override
  String get spacePolicyAuditRetention => 'Retention policy';

  @override
  String spacePolicyAuditAccessSummary(
    int revision,
    int roles,
    int groups,
    int assignments,
  ) {
    return 'Revision $revision · $roles roles · $groups groups · $assignments direct assignments';
  }

  @override
  String spacePolicyAuditSignedBy(String author) {
    return 'Signed by $author';
  }

  @override
  String get spacePolicyAuditScopeSpace => 'Entire community';

  @override
  String spacePolicyAuditScopeChannel(String channel) {
    return 'Channel $channel';
  }

  @override
  String get spacePolicyAuditRetentionInherit =>
      'inherits the community policy';

  @override
  String get spacePolicyAuditRetentionForever => 'keeps history';

  @override
  String get spacePolicyAuditMediaOnly => 'media only';

  @override
  String get spaceRecentActionsTitle => 'Recent actions';

  @override
  String get spaceRecentActionsHint =>
      'Signed administrative history. You see what your rights allow.';

  @override
  String get spaceRecentActionsEmpty => 'Nothing has been done here yet.';

  @override
  String get spaceRecentActionsWithheld => 'Event unavailable';

  @override
  String get spaceRecentActionsWithheldHint =>
      'Something happened here that your rights do not cover.';

  @override
  String spaceRecentActionsBy(String author) {
    return 'by $author';
  }

  @override
  String spaceActionMemberAdded(String member) {
    return 'Added $member';
  }

  @override
  String spaceActionMemberRemoved(String member) {
    return 'Removed $member';
  }

  @override
  String spaceActionMemberLeft(String member) {
    return '$member left';
  }

  @override
  String spaceActionRoleChanged(String member) {
    return 'Changed the role of $member';
  }

  @override
  String spaceActionOwnershipTransferred(String member) {
    return 'Handed ownership to $member';
  }

  @override
  String spaceActionMemberMuted(String member) {
    return 'Muted $member';
  }

  @override
  String spaceActionMemberUnmuted(String member) {
    return 'Unmuted $member';
  }

  @override
  String spaceActionMemberBanned(String member) {
    return 'Banned $member';
  }

  @override
  String spaceActionModerationApplied(String member) {
    return 'Moderated $member';
  }

  @override
  String spaceActionModerationRevoked(String member) {
    return 'Lifted a moderation action on $member';
  }

  @override
  String get spaceActionChannelCreated => 'Created a channel';

  @override
  String get spaceActionChannelUpdated => 'Changed a channel';

  @override
  String get spaceActionSpaceRenamed => 'Renamed the community';

  @override
  String get spaceActionSpaceDescriptionChanged => 'Changed the description';

  @override
  String get spaceActionSpaceProfileMediaChanged =>
      'Changed the avatar or cover';

  @override
  String get spaceActionRulesPublished => 'Published new rules';

  @override
  String spaceActionRulesAccepted(String member) {
    return '$member accepted the rules';
  }

  @override
  String get spaceActionAccessPolicyChanged => 'Changed roles and access';

  @override
  String get spaceActionRetentionChanged => 'Changed the retention policy';

  @override
  String get spaceActionSpaceArchived => 'Archived the community';

  @override
  String get spaceActionSpaceDeleted => 'Deleted the community';

  @override
  String get spaceActionSpaceRestored => 'Restored the community';

  @override
  String get spaceActionPostPinChanged => 'Changed the pinned publication';

  @override
  String get spaceActionRecommendationCampaignChanged =>
      'Changed a recommendation campaign';

  @override
  String get spaceActionRecommendationPolicyChanged =>
      'Changed the recommendation policy';

  @override
  String get spaceActionEncryptionRotated => 'Rotated the encryption key';

  @override
  String get spaceActionCheckpointRecorded => 'Recorded a control checkpoint';

  @override
  String spaceActionAuthorityWithdrawn(String member) {
    return 'Withdrew $member\'s authority retroactively';
  }

  @override
  String spaceActionAuthorityReturned(String member) {
    return 'Returned $member\'s authority';
  }

  @override
  String get spaceActionOther => 'Performed an administrative action';

  @override
  String spaceActionDetailChannel(String channel) {
    return 'Channel “$channel”';
  }

  @override
  String spaceActionDetailNewName(String name) {
    return 'New name: $name';
  }

  @override
  String spaceActionDetailRole(String role) {
    return 'Role: $role';
  }

  @override
  String spaceActionDetailModeration(String action) {
    return 'Action: $action';
  }

  @override
  String get spaceAccessDelegatedHint =>
      'You can manage only roles below your current permission ceiling. Your own roles and peer managers are locked.';

  @override
  String get spaceAccessEmpty =>
      'No custom roles yet. Built-in community roles continue to apply.';

  @override
  String get spaceAccessRoles => 'Custom roles';

  @override
  String get spaceAccessGroups => 'Participant groups';

  @override
  String get spaceAccessRoleAdd => 'Add role';

  @override
  String get spaceAccessRoleEdit => 'Edit role';

  @override
  String get spaceAccessRoleDelete => 'Delete role';

  @override
  String spaceAccessRoleDeleteConfirm(Object name) {
    return 'Delete the role “$name”? Its assignments will be removed in the same signed change.';
  }

  @override
  String get spaceAccessRoleName => 'Role name';

  @override
  String spaceAccessRoleGrantSummary(num areas, num permissions) {
    String _temp0 = intl.Intl.pluralLogic(
      permissions,
      locale: localeName,
      other: '$permissions permissions',
      one: '1 permission',
    );
    String _temp1 = intl.Intl.pluralLogic(
      areas,
      locale: localeName,
      other: '$areas areas',
      one: '1 area',
    );
    return '$_temp0 · $_temp1';
  }

  @override
  String get spaceAccessPermissionAreas => 'Permission areas';

  @override
  String get spaceAccessAddArea => 'Add another area';

  @override
  String get spaceAccessAddDenyArea => 'Deny area';

  @override
  String get spaceAccessDenyScopeLabel => 'Denied area';

  @override
  String get spaceAccessScopeLabel => 'Area';

  @override
  String get spaceAccessScopeTarget => 'Category or channel';

  @override
  String get spaceAccessScopeSpace => 'Entire community';

  @override
  String get spaceAccessScopeCategory => 'Category';

  @override
  String get spaceAccessScopeChannel => 'Channel';

  @override
  String get spaceAccessScopePosts => 'Publications';

  @override
  String get spaceAccessScopeModeration => 'Moderation';

  @override
  String get spaceAccessScopeMembers => 'Members';

  @override
  String get spaceAccessScopeRoles => 'Roles';

  @override
  String get spaceAccessScopeSettings => 'Settings';

  @override
  String get spaceAccessScopeEncryption => 'Encryption';

  @override
  String get spaceAccessScopeStorage => 'Storage';

  @override
  String get spaceAccessGroupAdd => 'Add group';

  @override
  String get spaceAccessGroupEdit => 'Edit group';

  @override
  String get spaceAccessGroupDelete => 'Delete group';

  @override
  String spaceAccessGroupDeleteConfirm(Object name) {
    return 'Delete the participant group “$name”?';
  }

  @override
  String get spaceAccessGroupName => 'Group name';

  @override
  String spaceAccessGroupSummary(num members, num roles) {
    String _temp0 = intl.Intl.pluralLogic(
      members,
      locale: localeName,
      other: '$members members',
      one: '1 member',
    );
    String _temp1 = intl.Intl.pluralLogic(
      roles,
      locale: localeName,
      other: '$roles roles',
      one: '1 role',
    );
    return '$_temp0 · $_temp1';
  }

  @override
  String get spaceAccessDirectRoles => 'Assign custom roles';

  @override
  String get spaceAccessNoRoles => 'Create a custom role before assigning it.';

  @override
  String get spacePermissionView => 'View community';

  @override
  String get spacePermissionDistributeContent => 'Distribute content';

  @override
  String get spacePermissionPublishMessages => 'Publish messages';

  @override
  String get spacePermissionPublishPosts => 'Publish posts';

  @override
  String get spacePermissionManagePosts => 'Manage posts';

  @override
  String get spacePermissionManageRecommendations => 'Manage recommendations';

  @override
  String get spacePermissionEnterVoice => 'Join voice';

  @override
  String get spacePermissionManageMembers => 'Manage members';

  @override
  String get spacePermissionManageRoles => 'Manage roles';

  @override
  String get spacePermissionModerate => 'Moderate';

  @override
  String get spacePermissionManageSettings => 'Manage settings';

  @override
  String get spacePermissionManageEncryption => 'Manage encryption';

  @override
  String get spacePermissionManageStorage => 'Manage storage and retention';

  @override
  String get spacePermissionManageChannels => 'Manage channels';

  @override
  String get spaceMemberMuted => 'Cannot publish until unmuted';

  @override
  String get spaceMemberUnmute => 'Allow publishing';

  @override
  String get spaceMemberPromote => 'Make administrator';

  @override
  String get spaceMemberDemote => 'Make member';

  @override
  String get spaceMemberRemove => 'Remove from community';

  @override
  String spaceMemberRemoveConfirm(String member) {
    return 'Remove $member and rotate access keys?';
  }

  @override
  String get spaceMemberBan => 'Block in community';

  @override
  String spaceMemberBanConfirm(String member) {
    return 'Permanently block $member? Their membership will be revoked and protected access keys will be rotated. The signed action remains in the moderation history and can be appealed.';
  }

  @override
  String get spaceMemberTransferOwnership => 'Transfer ownership';

  @override
  String spaceMemberTransferOwnershipConfirm(String member) {
    return 'Transfer ownership to $member? You will become an administrator, and only the new owner can transfer it back.';
  }

  @override
  String get spaceAuthorityWithdraw => 'Withdraw past authority';

  @override
  String get spaceAuthorityReturn => 'Return authority';

  @override
  String spaceAuthorityWithdrawConfirm(String member) {
    return 'From which point should $member\'s decisions stop counting? Blocks and mutes they applied after it are undone. Deleted content and key rotations cannot be brought back.';
  }

  @override
  String spaceAuthorityWithdrawSinceHours(int hours) {
    String _temp0 = intl.Intl.pluralLogic(
      hours,
      locale: localeName,
      other: 'The last $hours hours',
      one: 'The last hour',
    );
    return '$_temp0';
  }

  @override
  String spaceAuthorityWithdrawSinceDays(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'The last $days days',
      one: 'The last day',
    );
    return '$_temp0';
  }

  @override
  String get spaceAuthorityWithdrawSinceAlways =>
      'Everything they ever decided';

  @override
  String get spaceRenameTitle => 'Rename community';

  @override
  String get spaceRenameAction => 'Rename';

  @override
  String get spaceRenameDenied =>
      'You do not have permission to rename this community';

  @override
  String get spaceLeave => 'Leave community';

  @override
  String get spaceLeaveConfirm =>
      'You will lose access to its channels and publications. Protected keys will be rotated for the remaining members.';

  @override
  String get spaceOwnerLeaveHint =>
      'Transfer ownership to another member before leaving the community.';

  @override
  String get spaceReplicationTitle => 'Copy redistribution';

  @override
  String spaceReplicationNeighbors(int count) {
    return 'Distribute through $count nearby members';
  }

  @override
  String get spaceReplicationHint =>
      'Copies are held by members allowed to distribute content. More of them means better availability and recovery, at the cost of traffic here.';

  @override
  String get spaceYou => 'You';

  @override
  String get feedEmpty => 'Your feed is empty';

  @override
  String get feedEmptyHint =>
      'Publications from enabled communities will appear here in chronological order.';

  @override
  String get feedPostHide => 'Hide from Feed';

  @override
  String get feedPostHidden => 'Publication hidden from your Feed';

  @override
  String get feedPostUndo => 'Undo';

  @override
  String get feedPostHideFailed => 'Could not update this Feed preference';

  @override
  String get feedFilterTitle => 'Filter publications';

  @override
  String get feedFilterAll => 'All';

  @override
  String get feedFilterApply => 'Apply';

  @override
  String get feedFilterEmptyHint =>
      'No publications match the selected filters.';

  @override
  String get feedFilterUpdateFailed => 'Could not update the Feed filter';

  @override
  String get feedFilterMentionsOnly => 'Only publications that mention me';

  @override
  String get feedFilterMentionsOnlyHint =>
      'The canonical node_id is matched even when a contact name or DHT login is displayed.';

  @override
  String get feedFilterTypesTitle => 'Publication type';

  @override
  String get feedFilterTimeTitle => 'Publication time';

  @override
  String get feedFilterTimeAll => 'Any time';

  @override
  String get feedFilterTimeHour => 'Last hour';

  @override
  String get feedFilterTimeDay => 'Last day';

  @override
  String get feedFilterTimeWeek => 'Last week';

  @override
  String get feedFilterTimeMonth => 'Last month';

  @override
  String get feedFilterTimeCustom => 'Custom date and time';

  @override
  String get feedFilterCommunitiesTitle => 'Communities';

  @override
  String get feedFilterAllCommunities => 'All communities';

  @override
  String get chatsEmpty => 'No conversations yet';

  @override
  String get chatsEmptyHint => 'Start a new chat to begin messaging';

  @override
  String get chatNewMessageHint => 'Message';

  @override
  String get chatSend => 'Send';

  @override
  String get notificationNewMessage => 'New message';

  @override
  String get notificationMention => 'You were mentioned';

  @override
  String get notificationReply => 'Reply';

  @override
  String get notificationReplyHint => 'Message…';

  @override
  String get notificationsTitle => 'Notifications';

  @override
  String get notificationsEnabled => 'Show notifications';

  @override
  String get notificationsPreview => 'Message preview';

  @override
  String get notificationsPreviewHidden =>
      'Hidden (“new message”, no sender or text)';

  @override
  String get notificationsPreviewFull => 'Full (sender and text)';

  @override
  String get mentionsTitle => 'Mentions';

  @override
  String get mentionsOpenTooltip => 'All mentions';

  @override
  String get mentionsEmpty => 'No mentions yet';

  @override
  String get mentionsEmptyHint =>
      'Messages, community posts and comments that mention you will appear here.';

  @override
  String get mentionsLoadFailed => 'Could not load mentions';

  @override
  String get chatRequestSent =>
      'Waiting for a response — delivery may take time';

  @override
  String get chatRequestResent => 'Sent again — waiting for approval';

  @override
  String get chatRequestNotDelivered =>
      'The request is saved on this device. Relay delivery has not been confirmed yet.';

  @override
  String get chatRequestResend => 'Send again';

  @override
  String get chatRequestCancel => 'Cancel';

  @override
  String get chatRequestCancelTitle => 'Cancel request?';

  @override
  String get chatRequestCancelBody =>
      'Removes this request and conversation from your device. If it already reached them, they may have seen it.';

  @override
  String get chatBlockedContact => 'You blocked this contact';

  @override
  String chatHeldWhileBlocked(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count messages arrived while this contact was blocked',
      one: '1 message arrived while this contact was blocked',
    );
    return '$_temp0';
  }

  @override
  String get chatHeldShow => 'Show';

  @override
  String get chatHeldDiscard => 'Delete';

  @override
  String get chatHeldLoadFailed =>
      'Could not load messages saved while this contact was blocked.';

  @override
  String get chatRequestHint => 'Write a connection request…';

  @override
  String get chatAttachTooltip => 'Attach a file';

  @override
  String get chatVoiceMicDenied => 'Microphone access denied';

  @override
  String get chatVoiceTooltip => 'Voice message';

  @override
  String get chatVnoteTooltip => 'Video message';

  @override
  String get attachmentPreviewPhoto => 'Photo';

  @override
  String get attachmentPreviewVideo => 'Video';

  @override
  String get attachmentPreviewSticker => 'Sticker';

  @override
  String get stickerTitle => 'Stickers';

  @override
  String get stickerImport => 'Import from photos';

  @override
  String get groupCreateTitle => 'New group chat';

  @override
  String get groupCreateAction => 'Create';

  @override
  String get groupOperationFailed =>
      'Could not update the group. Check the network and try again.';

  @override
  String get groupEncrypted => 'End-to-end encrypted';

  @override
  String get groupEncryptionPending => 'Encryption upgrade pending';

  @override
  String get groupNameHint => 'Group chat name';

  @override
  String get groupNoMessages => 'No messages yet';

  @override
  String get groupMembersTooltip => 'Members';

  @override
  String get groupSyncSettingsTooltip => 'Chat synchronization';

  @override
  String get groupConvertToCommunity => 'Convert to community';

  @override
  String get groupHideAfterReadTitle => 'Hide after reading';

  @override
  String get groupHideAfterReadLocalTitle => 'Hide after reading (this device)';

  @override
  String get groupHideAfterReadSubtitle =>
      'Asks every member’s device to hide a message this long after it was first shown there. The log keeps the message — hiding is about the screen, and a device is free not to honour the request.';

  @override
  String get groupHideAfterReadLocalSubtitle =>
      'Only this device. If the group also asks for a window, the shorter of the two wins.';

  @override
  String get groupDisappearingTooltip => 'Disappearing messages';

  @override
  String get groupDisappearingTitle => 'Disappearing messages';

  @override
  String get groupDisappearingSubtitle =>
      'Messages in this group are erased for EVERYONE once the window passes. Only the owner can change it, and members on an older build keep their copies.';

  @override
  String get groupDisappearingOff => 'Do not delete';

  @override
  String get groupDisappearingCustom => 'Custom';

  @override
  String get groupDisappearingCustomTitle => 'Custom window';

  @override
  String get groupDisappearingMinutesSuffix => 'min';

  @override
  String get groupDisappearingFailed => 'Could not change the window';

  @override
  String get groupConvertConfirm =>
      'This chat becomes a community with channels, publications and a feed. Members and history are kept. It moves to Communities. This cannot be undone.';

  @override
  String get groupConvertAction => 'Convert';

  @override
  String get groupSyncNeighborsTitle => 'Chat synchronization';

  @override
  String groupSyncNeighborsLabel(int count) {
    return 'Neighbours: $count';
  }

  @override
  String get groupRouteSyncPending =>
      'Group sync is still pending. Updates or receipts are still queued. Messages may already have reached their recipients.';

  @override
  String get communityRouteSyncPending =>
      'Community sync is still pending. Updates or receipts are still queued. Messages may already have reached their recipients.';

  @override
  String get groupRouteCheck => 'Check group connections';

  @override
  String groupRouteDirect(int count, int ygg) {
    return 'Members connected directly — $count. Connected via Yggdrasil — $ygg.';
  }

  @override
  String groupRouteMediaDenied(int count) {
    return 'Connected members blocked from direct group call audio and video by your settings — $count. Direct calls require an accepted contact and P2P permission.';
  }

  @override
  String groupRouteMediaUnknown(int count) {
    return 'Connected members whose direct group call permission could not be checked — $count.';
  }

  @override
  String groupRouteFilesDenied(int count) {
    return 'Connected members your P2P settings prevent you from downloading attachments from directly — $count. Another permitted member may have a copy.';
  }

  @override
  String groupRouteFilesUnknown(int count) {
    return 'Connected members whose direct download permission could not be checked — $count.';
  }

  @override
  String groupRouteNostr(int count) {
    return 'Other members with a recent Nostr relay response — $count. Only recipients can confirm delivery.';
  }

  @override
  String groupRouteDisabled(int count) {
    return 'Chats with Nostr group updates turned off here — $count. Both contacts must enable updates in their private chat.';
  }

  @override
  String groupRouteRefreshNeeded(int count) {
    return 'Members without confirmed contact certificates for Nostr — $count. Connect directly in Veil to try to refresh them.';
  }

  @override
  String groupRouteWaiting(int count) {
    return 'Members without a recent Nostr relay response — $count.';
  }

  @override
  String groupRouteRejected(int count) {
    return 'Chats where all responding Nostr relays rejected the latest publication — $count. Check the relays selected in those private chats.';
  }

  @override
  String groupRouteUnconfirmed(int count) {
    return 'Chats where no Nostr relay confirmed the latest publication — $count.';
  }

  @override
  String groupRoutePreparationFailed(int count) {
    return 'Chats where xVeil could not prepare the latest Nostr publication — $count.';
  }

  @override
  String groupRoutePaused(int count) {
    return 'Nostr is paused for $count members. Their chat settings allow it only when no Veil relay is connected.';
  }

  @override
  String groupRoutePartial(int count) {
    return 'Members without a direct connection — $count.';
  }

  @override
  String get groupRouteLimit =>
      'Nostr can carry group and channel updates, attachment requests and availability notices. Calls and file transfers need a separate connection. To find a direct route through Nostr, both contacts must allow P2P and address sharing. A reachable address is still required. Queued messages retry automatically.';

  @override
  String get groupSyncNeighborsHint =>
      'How many members this device exchanges chat history with. More neighbours improve redundancy but use more traffic. This setting is local to this device.';

  @override
  String get groupRenameTitle => 'Rename group';

  @override
  String get groupRenameAction => 'Rename';

  @override
  String get groupRenameDenied =>
      'You don\'t have permission to rename this group';

  @override
  String groupMembers(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count members',
      one: '1 member',
    );
    return '$_temp0';
  }

  @override
  String get groupReply => 'Reply';

  @override
  String get groupAddMember => 'Add';

  @override
  String get groupMute => 'Mute';

  @override
  String get groupUnmute => 'Unmute';

  @override
  String get groupPromote => 'Make admin';

  @override
  String get groupDemote => 'Remove admin';

  @override
  String get groupRemove => 'Remove from group';

  @override
  String get groupLeave => 'Leave group';

  @override
  String get groupLeaveConfirm =>
      'You will stop receiving this group\'s messages.';

  @override
  String get groupNoContactsToAdd => 'No contacts left to add';

  @override
  String get groupImageOnly => 'Pick an image file';

  @override
  String get groupImageTooLarge => 'Image too large to send inline';

  @override
  String get reactorsTitle => 'Reactions';

  @override
  String get reactorsYou => 'You';

  @override
  String get settingsShowReactions => 'Show reactions';

  @override
  String get settingsShowReactionsHint =>
      'Reaction chips under messages and the quick-react bar in the message menu. Hiding is local only — reactions keep syncing.';

  @override
  String get stickerEmpty => 'No stickers yet — import your own pictures';

  @override
  String get stickerSharePack => 'Share pack';

  @override
  String get stickerPackTitle => 'Sticker pack';

  @override
  String get stickerPackDownload => 'Download';

  @override
  String get stickerPackInstall => 'Install';

  @override
  String stickerImported(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count stickers added',
      one: '1 sticker added',
    );
    return '$_temp0';
  }

  @override
  String get stickerPackChooseTarget => 'Add to which pack?';

  @override
  String get stickerPackNew => 'New pack…';

  @override
  String get stickerPackNameHint => 'Pack name';

  @override
  String get stickerPackRename => 'Rename';

  @override
  String get stickerPackDelete => 'Delete pack';

  @override
  String stickerPackDeleteConfirm(String name) {
    return 'Delete \"$name\" and its stickers?';
  }

  @override
  String get stickerPackUnsigned => 'Unsigned pack';

  @override
  String stickerPackSignedBy(String author) {
    return 'Signed by $author';
  }

  @override
  String get stickerPackBadSignature =>
      'Signature check failed — pack not installed';

  @override
  String get chatVnoteDenied => 'Camera or microphone access denied';

  @override
  String get chatVoiceRecordFailed => 'Couldn\'t record — try again';

  @override
  String get chatVoiceTranscribe => 'Transcribe';

  @override
  String get chatVoiceTranscribing => 'Transcribing…';

  @override
  String get chatVoiceTranscribeAs => 'Read in another language…';

  @override
  String get chatVoiceTranscribeLanguage => 'Language';

  @override
  String get chatVoiceTranscribeFailed => 'Couldn\'t transcribe';

  @override
  String get chatFileSave => 'Save';

  @override
  String get chatFileSaved => 'File saved';

  @override
  String get chatFileSaveFailed => 'Couldn\'t save the file';

  @override
  String get chatFileIntegrityFailed =>
      'Couldn\'t verify this attachment. Get a fresh copy.';

  @override
  String get chatFileTooLarge => 'File is too large';

  @override
  String get chatFileUnreadable => 'Couldn\'t read the file';

  @override
  String get chatAttachmentSendFailed =>
      'Could not send the attachment. Try again.';

  @override
  String get chatDraftSaveFailed => 'Could not save your message. Try again.';

  @override
  String get chatRequestQueueFailed =>
      'Your greeting was saved in the chat. The request could not be queued.';

  @override
  String get chatMsgEdit => 'Edit';

  @override
  String get chatMsgDeleteForEveryone => 'Delete for everyone';

  @override
  String get chatMsgDeleteForMe => 'Delete for me';

  @override
  String get chatMsgCopy => 'Copy text';

  @override
  String get chatMsgCopied => 'Copied';

  @override
  String get chatLoadEarlier => 'Load earlier messages';

  @override
  String get settingsChatPageSize => 'Messages per page';

  @override
  String get settingsChatPageSizeHint =>
      'How many recent messages a chat loads; older ones load on demand';

  @override
  String get settingsCloseToTray => 'Close to tray';

  @override
  String get settingsCloseToTrayHint =>
      'Closing the window hides it to the system tray and keeps running, so messages and notifications keep arriving. Off = closing quits.';

  @override
  String get navStorage => 'Storage';

  @override
  String get navVideo => 'Video';

  @override
  String get navMusic => 'Music';

  @override
  String get mediaAll => 'All';

  @override
  String get mediaDevice => 'On this device';

  @override
  String get mediaCloud => 'Cloud';

  @override
  String get mediaChannels => 'Channels';

  @override
  String get mediaFavorites => 'Favorites';

  @override
  String get mediaHistory => 'History';

  @override
  String get mediaImport => 'Import private copies';

  @override
  String get mediaImportFailed =>
      'Some files could not be imported. Check their availability and free space.';

  @override
  String get mediaPlaylistName => 'Playlist name';

  @override
  String get mediaNewPlaylist => 'New playlist';

  @override
  String get mediaPlaylists => 'Playlists';

  @override
  String get mediaAddToPlaylist => 'Add to playlist';

  @override
  String get mediaAddedToPlaylist => 'Added to playlist';

  @override
  String get mediaRemoveLocal => 'Remove local copy';

  @override
  String get mediaRemoveLocalBody =>
      'This removes the imported copy from this identity’s library, not the original file or any cloud or channel media.';

  @override
  String get mediaUnavailable => 'Media is unavailable';

  @override
  String get mediaUpdateFailed => 'Could not update the media library.';

  @override
  String get mediaPlayAll => 'Play playlist';

  @override
  String get mediaEditPlaylist => 'Edit playlist';

  @override
  String get mediaSomeUnavailable =>
      'Some entries are not currently available or loaded.';

  @override
  String get mediaImporting => 'Importing a private copy';

  @override
  String get mediaPreparing => 'Preparing media';

  @override
  String get mediaStopWaiting => 'Stop waiting';

  @override
  String get mediaSourceError => 'Some sources could not be read.';

  @override
  String get mediaRetry => 'Retry';

  @override
  String get mediaEmpty => 'No media in this selection.';

  @override
  String get mediaLoadOlder => 'Load older channel posts';

  @override
  String get mediaAddFavorite => 'Add to favorites';

  @override
  String get mediaRemoveFavorite => 'Remove from favorites';

  @override
  String get mediaDeletePlaylist => 'Delete playlist';

  @override
  String get mediaDeletePlaylistBody =>
      'Only the list is removed. Its media files are kept.';

  @override
  String get mediaPlaybackSettings => 'Playback settings';

  @override
  String get mediaPlaybackSpeed => 'Speed';

  @override
  String get mediaPlaybackVolume => 'Volume';

  @override
  String get mediaAudioTrack => 'Audio track';

  @override
  String mediaTrackNumber(int number) {
    return 'Track $number';
  }

  @override
  String get mediaSubtitles => 'Subtitles';

  @override
  String get mediaSubtitlesOff => 'Off';

  @override
  String get mediaLoadSubtitles => 'Open subtitles (SRT, VTT)';

  @override
  String get mediaSubtitleFailed =>
      'Could not read the subtitle file. Use a UTF-8 SRT or VTT file up to 2 MB.';

  @override
  String get mediaPlaybackSettingFailed =>
      'The player could not apply a playback setting.';

  @override
  String get mediaFullView => 'Expand player';

  @override
  String get mediaExitFullView => 'Exit expanded view';

  @override
  String get mediaShuffle => 'Shuffle';

  @override
  String get mediaShuffleBody =>
      'Mix upcoming items. The current item stays in place.';

  @override
  String get mediaRepeat => 'Repeat';

  @override
  String get mediaRepeatOff => 'Off';

  @override
  String get mediaRepeatAll => 'Entire queue';

  @override
  String get mediaRepeatOne => 'Current item';

  @override
  String get mediaSort => 'Sort library';

  @override
  String get mediaSortRecent => 'Most recent';

  @override
  String get mediaSortTitle => 'By title';

  @override
  String get mediaSortSize => 'By size';

  @override
  String get mediaLibrarySettings => 'Library settings';

  @override
  String get mediaQueue => 'Playback queue';

  @override
  String get mediaNowPlaying => 'Now playing';

  @override
  String get mediaPlayNow => 'Play now';

  @override
  String get mediaPrevious => 'Previous';

  @override
  String get mediaNext => 'Next';

  @override
  String get mediaResumeQueue => 'Continue saved queue';

  @override
  String get mediaClearQueue => 'Clear saved queue';

  @override
  String get mediaAddToQueue => 'Add to queue';

  @override
  String get mediaPlayNext => 'Play next';

  @override
  String get mediaAddedToQueue => 'Added to queue';

  @override
  String get mediaQueueSelected => 'Selected item';

  @override
  String mediaQueueLimit(int number) {
    return 'Choose up to $number items for one queue. Narrow the selection or use a playlist.';
  }

  @override
  String get mediaCreatorStudio => 'Creator studio';

  @override
  String get mediaPublishVideo => 'Publish video';

  @override
  String get mediaCreatorAdvanced => 'Advanced video options';

  @override
  String get mediaAddCover => 'Add cover';

  @override
  String get mediaReplaceCover => 'Replace cover';

  @override
  String get mediaCover => 'Cover';

  @override
  String get mediaAddSubtitleTrack => 'Add subtitles (SRT, VTT)';

  @override
  String mediaSubtitleTrackCount(int number) {
    return 'Subtitle tracks: $number';
  }

  @override
  String get mediaVideoTags => 'Categories and tags';

  @override
  String get mediaVideoTagsHint =>
      'Separate up to 12 tags with commas. They appear as hashtags in the description.';

  @override
  String get mediaTagInvalid =>
      'Check the tags: up to 12, letters, numbers, underscores or hyphens.';

  @override
  String get mediaSupplementFailed =>
      'Could not attach the cover or subtitles. Check the file format, size and access.';

  @override
  String get mediaVideoRequired => 'Select one primary video file.';

  @override
  String get mediaInvalidVideoSupplements =>
      'A cover and subtitle tracks belong to one video publication. Select one video or remove the extra attachments.';

  @override
  String get mediaCreatorAudioHint =>
      'For multiple audio languages, upload a video file containing the audio tracks. The viewer can select tracks on supported players.';

  @override
  String get mediaCreatorChannelHint =>
      'Choose a channel to manage your videos. Its access rules determine who can publish and who can view them.';

  @override
  String get mediaCreatorNoChannels => 'You have no member channels yet.';

  @override
  String get mediaMembersOnly => 'Members only';

  @override
  String get mediaAudienceUnknown => 'Audience unknown';

  @override
  String get mediaCreatorCanPublish => 'Can publish';

  @override
  String get mediaCreatorManageOnly => 'View own publications';

  @override
  String get mediaSubtitleUnavailable =>
      'This subtitle track could not be loaded.';

  @override
  String get mediaLoadingSubtitles => 'Loading subtitles';

  @override
  String get mediaVideoComments => 'Comments';

  @override
  String get mediaOpenChannel => 'Open channel';

  @override
  String get mediaAllTopics => 'All topics';

  @override
  String get mediaVideoDetails => 'Video details';

  @override
  String get navMenuTiles => 'Menu';

  @override
  String get cloudTitle => 'Personal cloud';

  @override
  String get cloudUnavailable =>
      'Cloud sync is unavailable until the node is ready';

  @override
  String get cloudEmpty => 'Your cloud is empty';

  @override
  String get cloudEmptyHint =>
      'Files and notes are encrypted locally and replicated only between your own linked devices.';

  @override
  String get cloudAdd => 'Add to cloud';

  @override
  String get cloudAddFile => 'Add file';

  @override
  String get cloudAddNote => 'New note';

  @override
  String get cloudImported => 'File added to your cloud';

  @override
  String get cloudImportFailed => 'Could not import the file';

  @override
  String get cloudLoadFailed => 'Could not load the cloud index';

  @override
  String get cloudIndexUnreadable =>
      'The saved index is incomplete or contains records this version cannot read.';

  @override
  String get cloudReplication => 'Keep on this device';

  @override
  String get cloudModeAll => 'Everything';

  @override
  String get cloudModeSelected => 'Selected';

  @override
  String get cloudModeIndex => 'Index only';

  @override
  String get cloudModeAllHint => 'Automatically download every cloud item';

  @override
  String get cloudModeSelectedHint =>
      'Automatically download only files and notes marked in their menus to this device';

  @override
  String get cloudModeIndexHint => 'Show the index and download only on demand';

  @override
  String get cloudLocal => 'on this device';

  @override
  String get cloudRemote => 'in cloud';

  @override
  String get cloudChangedElsewhere => 'changed on another device';

  @override
  String get cloudUsage => 'Storage used';

  @override
  String get cloudUsageOnThisDevice => 'On this device';

  @override
  String get cloudUsageInCloud => 'Everything in the index';

  @override
  String get cloudUsageByDevice => 'By device';

  @override
  String get cloudUsageThisDevice => 'this device';

  @override
  String cloudUsageItems(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count items',
      one: '1 item',
      zero: 'no items',
    );
    return '$_temp0';
  }

  @override
  String cloudUsageNotHeldHere(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count items are not held here',
      one: '1 item is not held here',
      zero: 'everything is here',
    );
    return '$_temp0';
  }

  @override
  String cloudReplicas(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count verified copies',
      one: '1 verified copy',
      zero: 'no verified copies',
    );
    return '$_temp0';
  }

  @override
  String get cloudDownload => 'Download to this device';

  @override
  String get cloudExport => 'Save to a file…';

  @override
  String get cloudExportDone => 'File saved';

  @override
  String get cloudExportFailed => 'Could not save the file';

  @override
  String get cloudShare => 'Share with contact';

  @override
  String get cloudShareTitle => 'Share with';

  @override
  String get cloudNoContacts => 'No accepted contacts to share with';

  @override
  String get cloudShared => 'File shared';

  @override
  String get cloudShareFailed => 'Could not share the file';

  @override
  String get cloudPublicLink => 'Private link';

  @override
  String get cloudPublicCopy => 'Copy link';

  @override
  String get cloudPublicCopied => 'Private link copied';

  @override
  String get cloudPublicRevoke => 'Revoke link';

  @override
  String get cloudPublicRevoked =>
      'Link revoked; existing downloads cannot be erased';

  @override
  String get cloudPublicFailed => 'Could not create the private link';

  @override
  String get cloudShareLookupFailed =>
      'Could not load the existing sharing links. No new link was created.';

  @override
  String get cloudFolderShareRefreshFailed =>
      'Could not confirm the folder update. Its previous shared contents may still be available.';

  @override
  String get cloudShareCreatedCopyUnconfirmed =>
      'The link was created, but copying was not confirmed. Open sharing again to copy or revoke it.';

  @override
  String get cloudShareHistoryUnconfirmed =>
      'The link is saved on this device, but its recovery and synchronization record was not confirmed. Open sharing again to retry saving it.';

  @override
  String get cloudShareCleanupPending =>
      'Cleanup of local share records is not yet confirmed. It can be retried during a later synchronization.';

  @override
  String get cloudShareHostingPending =>
      'This link is saved, but hosting on this device is not ready. Availability from other devices has not been verified.';

  @override
  String get cloudShareHostingNeedsRefresh =>
      'The saved folder listing is not being served. Refresh the shared folder to publish its contents again.';

  @override
  String get cloudShareHostingExpired =>
      'This link has expired. Revoke it and create a new one.';

  @override
  String get cloudPublicImport => 'Open private link';

  @override
  String get cloudPublicPasteHint => 'Paste an xveil://cloud link';

  @override
  String get cloudPublicOpenFailed =>
      'Could not open or verify the private link';

  @override
  String get cloudSelect => 'Auto-download to this device';

  @override
  String get cloudUnselect => 'Stop auto-downloading to this device';

  @override
  String get cloudSelectHelp =>
      'Applies in Selected mode. Turning it off does not delete files already downloaded.';

  @override
  String get cloudVerify => 'Verify and repair';

  @override
  String get cloudVerifyOk => 'Local cloud files passed verification';

  @override
  String cloudVerifyFailed(String reason) {
    return 'Could not verify cloud files. $reason';
  }

  @override
  String get cloudManifestUnavailable =>
      'The data needed to verify the local file is missing or damaged.';

  @override
  String cloudRepairStarted(int count) {
    return 'Repair requested for $count damaged files';
  }

  @override
  String get cloudDelete => 'Delete';

  @override
  String get cloudDeleteTitle => 'Delete from your cloud?';

  @override
  String get cloudDeleteBody =>
      'The item will disappear from every linked device. This device keeps it in the trash until you empty it.';

  @override
  String cloudStorageUpdateFailed(String reason) {
    return 'Could not update cloud storage. $reason';
  }

  @override
  String get cloudTrash => 'Trash';

  @override
  String get cloudTrashEmptyState => 'The trash is empty';

  @override
  String get cloudTrashHint =>
      'Deleted items stay on this device until the trash is emptied. Other devices already see them as gone.';

  @override
  String get cloudTrashRestore => 'Restore';

  @override
  String get cloudTrashDeleteForever => 'Delete forever';

  @override
  String get cloudTrashEmptyAction => 'Empty trash';

  @override
  String cloudTrashRestored(String name) {
    return 'Restored “$name”';
  }

  @override
  String get cloudTrashEmptied => 'Trash emptied';

  @override
  String get cloudSharedEmpty => 'No files in this shared folder yet';

  @override
  String get cloudSharedAddFile => 'Add a file from your cloud';

  @override
  String get cloudSharedAddEmpty => 'No local cloud files available to share';

  @override
  String get cloudSharedFetch => 'Download';

  @override
  String get cloudSharedFetchFailed => 'Could not download the file';

  @override
  String get cloudPublicDirPublish => 'Publish under my nickname';

  @override
  String get cloudPublicDirWarning =>
      'Anyone who knows your nickname will see this folder and that it belongs to you. This is public and tied to your identity — unlike a one-off share link. New files you add to the folder become visible too.';

  @override
  String get cloudPublicDirConfirm => 'Publish publicly';

  @override
  String get cloudPublicDirPublished => 'Folder published under your nickname';

  @override
  String get cloudPublicDirFailed => 'Could not publish the directory';

  @override
  String get cloudPublicDirOpen => 'Open a public directory';

  @override
  String get cloudPublicDirNicknameHint => 'nickname';

  @override
  String get cloudPublicDirResolve => 'Open';

  @override
  String get cloudPublicDirNotFound => 'No public directory for that nickname';

  @override
  String get cloudPublicDirUnpublish => 'Stop publishing';

  @override
  String get cloudPublicDirUnpublished => 'Directory unpublished';

  @override
  String get cloudPublicDirStateUnavailable =>
      'Could not read the saved public directory. No new directory state was written.';

  @override
  String get cloudPublicDirWithdrawPending =>
      'Withdrawal of the public directory is not yet confirmed. Try again before deleting the folder.';

  @override
  String get cloudPublicDirPublishPending =>
      'Publication is pending confirmation. The link is saved and the app will retry.';

  @override
  String get cloudPublicDirCleanupPending =>
      'The previous directory link has not yet been withdrawn. Its cleanup will be retried.';

  @override
  String get cloudNewFolder => 'New folder';

  @override
  String get cloudFolderNameHint => 'Folder name';

  @override
  String get cloudFolderCreate => 'Create';

  @override
  String get cloudFolderRename => 'Rename folder';

  @override
  String get cloudFolderDelete => 'Delete folder';

  @override
  String cloudFolderDeleteTitle(String name) {
    return 'Delete folder \"$name\"?';
  }

  @override
  String get cloudFolderDeleteBody =>
      'Everything inside moves up to the nearest remaining folder. Nothing is deleted from your cloud.';

  @override
  String get cloudMoveFolder => 'Move folder';

  @override
  String get cloudStorageRoot => 'Storage';

  @override
  String get cloudFolderShare => 'Share folder link';

  @override
  String get cloudFolderShareCreated => 'Folder link copied';

  @override
  String get cloudFolderShareEmpty =>
      'This folder has no downloaded files to share yet';

  @override
  String get cloudFolderShareFailed => 'Could not create the folder link';

  @override
  String get cloudFolderShareExisting => 'Folder link';

  @override
  String get cloudFolderShareRevoke => 'Revoke link';

  @override
  String get cloudFolderShareRevoked => 'Folder link revoked';

  @override
  String get cloudFolderShareRefresh => 'Update shared contents';

  @override
  String get cloudFolderShareRefreshed => 'Shared folder updated';

  @override
  String get cloudFolderOpen => 'Open folder link';

  @override
  String get cloudFolderOpenHint => 'Paste an xveil://cloud folder link';

  @override
  String get cloudFolderOpenTitle => 'Shared folder';

  @override
  String get cloudFolderOpenFailed => 'Could not open the folder link';

  @override
  String get cloudFolderFileDownload => 'Download';

  @override
  String get cloudFolderFileDownloaded => 'Saved to your cloud';

  @override
  String get cloudFolderFileFailed => 'Could not download the file';

  @override
  String get cloudFolderEmpty => 'This folder is empty';

  @override
  String cloudFolderItems(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count items',
      one: '1 item',
      zero: 'empty',
    );
    return '$_temp0';
  }

  @override
  String get cloudMoveToFolder => 'Move to folder';

  @override
  String get cloudMoveToRoot => 'Storage root';

  @override
  String get cloudFolderMoved => 'Document moved';

  @override
  String get cloudRename => 'Rename';

  @override
  String get cloudRenameHint => 'File name';

  @override
  String get cloudSearch => 'Search';

  @override
  String get cloudSearchHint => 'Search in storage';

  @override
  String get cloudSearchEmpty => 'Nothing found';

  @override
  String get cloudSettings => 'Cloud settings';

  @override
  String get cloudSyncRouteHint =>
      'File and note contents need a direct connection or a Veil relay. Nostr can help linked devices find each other. To check a connection, open the other device’s menu.';

  @override
  String get cloudSort => 'Sort';

  @override
  String get cloudSortByName => 'By name';

  @override
  String get cloudSortByDate => 'By date';

  @override
  String get cloudSortBySize => 'By size';

  @override
  String cloudSelectedCount(int count) {
    return '$count selected';
  }

  @override
  String cloudBulkDeleteTitle(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count items',
      one: '1 item',
    );
    return 'Delete $_temp0 from your cloud?';
  }

  @override
  String get cloudFolderEmptyHint =>
      'Notes and files you create here will stay in this folder.';

  @override
  String get cloudSingleCopy => 'single copy';

  @override
  String get cloudNoteNew => 'New note';

  @override
  String get cloudNoteEdit => 'Edit note';

  @override
  String get cloudNoteTitleHint => 'Title';

  @override
  String get cloudNotePreview => 'Preview';

  @override
  String get cloudNoteEditAction => 'Edit';

  @override
  String get cloudNoteBodyHint => 'Write a private note…';

  @override
  String get cloudNoteSave => 'Save';

  @override
  String get cloudNoteDiscardTitle => 'Discard changes?';

  @override
  String get cloudNoteDiscardBody =>
      'Your unsaved changes to this note will be lost.';

  @override
  String get cloudNoteDiscard => 'Discard changes';

  @override
  String get cloudNoteLoadFailed => 'Could not load or verify the note';

  @override
  String get cloudNoteSaveFailed => 'Could not save the note';

  @override
  String get cloudNoteTitleRequired => 'Enter a title';

  @override
  String get cloudNoteTooLarge => 'The note is too large (maximum 1 MiB)';

  @override
  String get cloudNoteConflictTitle => 'This note changed on another device';

  @override
  String get cloudNoteConflictBody =>
      'Review the current cloud version and merge it with your draft before saving.';

  @override
  String get cloudNoteRemoteVersion => 'Current cloud version';

  @override
  String get cloudNoteYourDraft => 'Your merged draft';

  @override
  String get cloudNoteUseRemote => 'Use cloud version';

  @override
  String get cloudNoteSaveMerged => 'Save merged version';

  @override
  String cloudNoteBranches(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count offline versions',
      one: '1 version',
    );
    return '$_temp0 preserved';
  }

  @override
  String get cloudNoteReviewBranches => 'Review versions';

  @override
  String cloudNoteVersion(int number) {
    return 'Preserved version $number';
  }

  @override
  String get cloudNoteBranchesUnavailable =>
      'Download every preserved version before merging';

  @override
  String get cloudNoteMergeReady =>
      'Merge prepared — save the note to resolve every version';

  @override
  String get cloudAttachment => 'Attachment';

  @override
  String get cloudAttachmentMissing => 'Attachment unavailable';

  @override
  String get cloudAttachmentGone =>
      'This attachment is no longer in your cloud';

  @override
  String get cloudAttachmentInsert => 'Attach a file';

  @override
  String get cloudAttachmentPick => 'Attach from your cloud';

  @override
  String get cloudAttachmentUpload => 'Upload a new file…';

  @override
  String get cloudAttachmentEmpty => 'Nothing in your cloud to attach yet';

  @override
  String get cloudAttachmentFetched => 'Attachment downloaded to this device';

  @override
  String get cloudAttachmentFetchFailed => 'Could not download the attachment';

  @override
  String get settingsCatAccount => 'Identities & account';

  @override
  String get settingsCatAccountHint => 'Profile, devices and recovery';

  @override
  String get spaceCallsTitle => 'Space defaults';

  @override
  String get identityCallsInherit => 'Use space defaults';

  @override
  String get identityCallsTitle => 'Incoming calls for this identity';

  @override
  String get identityCallsDirect => 'Direct calls';

  @override
  String get identityCallsDirectHint =>
      'When off, incoming calls are declined.';

  @override
  String get identityCallsGroup => 'Group calls';

  @override
  String get identityCallsGroupHint =>
      'You can still join manually when ringing is off.';

  @override
  String get identityCallsRetry => 'Could not load call settings. Retry';

  @override
  String get identityCallsSaveFailed =>
      'Could not save changes. Previous settings still apply.';

  @override
  String get settingsCatPrivacy => 'Privacy';

  @override
  String get settingsCatPrivacyHint => 'Screen lock, quick unlock and calls';

  @override
  String get settingsCatChats => 'Chats & notifications';

  @override
  String get settingsCatChatsHint =>
      'Notifications, reactions and background activity';

  @override
  String get settingsOpenDataFolder => 'Open file location';

  @override
  String get settingsOpenDataFolderHint =>
      'The current xVeil profile folder on this computer';

  @override
  String get settingsDataFolderError => 'Could not open the xVeil data folder.';

  @override
  String get settingsCatData => 'Data & storage';

  @override
  String get settingsCatDataHint => 'Files and free space';

  @override
  String get settingsCatAppearanceHint => 'Themes, language and folders';

  @override
  String get searchHint => 'Search';

  @override
  String get searchMessagesSection => 'Messages';

  @override
  String get searchNoResults => 'No results';

  @override
  String get chatMsgPin => 'Pin';

  @override
  String get chatMsgUnpin => 'Unpin';

  @override
  String get chatPinnedLabel => 'Pinned message';

  @override
  String get savedMessages => 'Saved Messages';

  @override
  String get savedNoteHint => 'Note to self…';

  @override
  String get chatFormatTooltip => 'Formatting';

  @override
  String get chatFormatBold => 'Bold';

  @override
  String get chatFormatItalic => 'Italic';

  @override
  String get chatFormatUnderline => 'Underline';

  @override
  String get chatFormatStrike => 'Strikethrough';

  @override
  String get chatFormatCode => 'Code';

  @override
  String get chatFormatSpoiler => 'Spoiler';

  @override
  String get chatFormatQuote => 'Quote';

  @override
  String get chatLinkCopied => 'Link copied';

  @override
  String get chatCodeCopied => 'Code copied';

  @override
  String get linkDialogTitle => 'Open link?';

  @override
  String get linkOpen => 'Open';

  @override
  String get linkCopy => 'Copy';

  @override
  String get clipboardCopyUnconfirmed =>
      'Could not confirm copying to the clipboard. Try again.';

  @override
  String get chatLinkInviteTitle => 'Contact invite';

  @override
  String get chatLinkInviteAction => 'Add contact';

  @override
  String get chatLinkPeersTitle => 'Network entry nodes';

  @override
  String get chatLinkPeersAction => 'Add nodes';

  @override
  String get chatLinkDeviceTitle => 'Device link';

  @override
  String get chatLinkDeviceBody =>
      'This link joins a device to an identity. It is not applied from a chat: open Devices and paste it there yourself.';

  @override
  String get chatLinkDeviceAction => 'Open Devices';

  @override
  String get chatLinkProxyTitle => 'Shared exit';

  @override
  String get chatLinkProxyAction => 'Add exit';

  @override
  String get chatLinkProxyBody =>
      'Traffic you route through this exit is visible to it: it sees where you are going, though not who you are. Add it only if you trust whoever runs it.';

  @override
  String chatLinkProxyAdded(Object name) {
    return 'Exit added: $name';
  }

  @override
  String get chatLinkProxyKnown => 'That exit is already in your list';

  @override
  String get linkOpenFailed => 'Couldn\'t open the link';

  @override
  String get p2pSelectedTitle => 'Selected contacts';

  @override
  String get p2pSelectedHint =>
      'Contacts allowed direct P2P under the \"Only selected\" policy. Turn one on to grant it; off follows the global policy.';

  @override
  String get p2pSelectedEmpty => 'No accepted contacts yet';

  @override
  String get trayShow => 'Show';

  @override
  String get trayHide => 'Hide';

  @override
  String get trayIdentities => 'Identities';

  @override
  String get trayLock => 'Lock';

  @override
  String get trayQuit => 'Quit';

  @override
  String trayUnread(String count) {
    return '$count unread';
  }

  @override
  String get chatDeleteChatTitle => 'Delete this chat?';

  @override
  String get chatDeleteChatBody =>
      'The conversation and all its messages are erased from this device. The other person is not notified.';

  @override
  String get chatDeleteNotifyPeer => 'Notify the other person';

  @override
  String get chatDeletedByPeer =>
      'The other person deleted this chat on their device';

  @override
  String get chatDisappearingTitle => 'Disappearing messages';

  @override
  String get chatDisappearingSubtitle =>
      'Messages in this chat are erased on BOTH devices once the window passes. Either of you can change it.';

  @override
  String get chatDisappearingOff => 'Off';

  @override
  String get chatHideAfterReadTitle => 'Hide after reading';

  @override
  String get chatHideAfterReadSubtitle =>
      'Counted from the moment each device first showed the message, so the moments differ. The message is hidden, not deleted, and a device is free not to honour it — there are no read receipts here and nothing to enforce it with.';

  @override
  String chatDisappearingSetNotice(String window) {
    return 'Disappearing messages: $window';
  }

  @override
  String chatHideAfterReadNotice(String window) {
    return 'Hide after reading: $window';
  }

  @override
  String chatDisappearingAndHideNotice(String window, String readWindow) {
    return 'Disappearing messages: $window · hide after reading: $readWindow';
  }

  @override
  String get chatDisappearingOffNotice => 'Disappearing messages turned off';

  @override
  String chatDisappearingSeconds(int n) {
    return '$n sec';
  }

  @override
  String chatDisappearingMinutes(int n) {
    return '$n min';
  }

  @override
  String chatDisappearingHours(int n) {
    return '$n h';
  }

  @override
  String chatDisappearingDays(int n) {
    return '$n d';
  }

  @override
  String get chatEditTitle => 'Edit message';

  @override
  String get chatEditSave => 'Save';

  @override
  String get chatDeleteTitle => 'Delete message?';

  @override
  String get chatDeleteForMeBody =>
      'It is permanently erased here and on your other devices.';

  @override
  String get chatDeleteForEveryoneBody =>
      'It is erased here and a delete request is sent to the other person — but they may already have seen or copied it.';

  @override
  String get chatDeleteConfirm => 'Delete';

  @override
  String chatDeleteIncomplete(int count) {
    return 'Could not confirm completion of $count deletions. Local copies may already be removed; cleanup or synchronization may be incomplete.';
  }

  @override
  String get chatEditUnconfirmed =>
      'Could not confirm the edit was saved and queued. Check the current message before trying again.';

  @override
  String get chatEdited => 'edited';

  @override
  String get chatMenuRetention => 'Auto-delete';

  @override
  String get retentionUnlimited => 'Never';

  @override
  String get retention7 => 'After 1 week';

  @override
  String get retention30 => 'After 1 month';

  @override
  String get retention90 => 'After 3 months';

  @override
  String get retention365 => 'After 1 year';

  @override
  String get retentionCustom => 'Custom…';

  @override
  String retentionCustomN(int days) {
    return 'Custom ($days days)';
  }

  @override
  String get retentionCustomTitle => 'Delete after (days)';

  @override
  String get retentionDaysSuffix => 'days';

  @override
  String get retentionApplied => 'Older messages will be deleted';

  @override
  String get chatMenuRename => 'Rename';

  @override
  String get chatRenameTitle => 'Local name';

  @override
  String get chatMenuPin => 'Pin to top';

  @override
  String get chatMenuUnpin => 'Unpin';

  @override
  String get chatMenuMute => 'Mute notifications';

  @override
  String get chatMenuUnmute => 'Unmute notifications';

  @override
  String get notificationMuteModeTitle => 'What should still notify you?';

  @override
  String get notificationMuteMentionsOnly => 'Mentions only';

  @override
  String get notificationMuteMentionsOnlyHint =>
      'Silence new-message alerts, but notify when you are mentioned';

  @override
  String get notificationMuteNone => 'Nothing';

  @override
  String get notificationMuteNoneHint =>
      'Silence all alerts, including mentions';

  @override
  String notificationMuteCurrentMentionsOnly(String until) {
    return 'Mentions only until $until';
  }

  @override
  String notificationMuteCurrentNone(String until) {
    return 'Muted until $until';
  }

  @override
  String get chatMenuMarkRead => 'Mark as read';

  @override
  String get chatMenuArchive => 'Archive';

  @override
  String get chatMenuUnarchive => 'Unarchive';

  @override
  String get chatsArchiveSection => 'Archive';

  @override
  String get chatMenuFolders => 'Folders';

  @override
  String get chatsFolderAll => 'All';

  @override
  String get chatsFolderNew => 'New folder';

  @override
  String get chatsFolderName => 'Folder name';

  @override
  String get chatsFolderRename => 'Rename folder';

  @override
  String get chatsFolderDelete => 'Delete folder';

  @override
  String get chatsFolderUnnamed => 'Untitled';

  @override
  String get chatsFolderEmpty => 'No chats in this folder';

  @override
  String get chatsFolderNoneYet => 'No folders yet';

  @override
  String get chatMsgRequestSignature => 'Request signature';

  @override
  String get chatSignatureRequested => 'Signature requested';

  @override
  String get chatSignaturePending => 'Awaiting the author\'s signature';

  @override
  String get chatSignatureVerified => 'Authorship verified';

  @override
  String get chatSignatureRefused => 'The author declined to sign';

  @override
  String get chatSignatureFailed => 'Signature did not verify';

  @override
  String signatureAskTitle(String who) {
    return '$who asks you to confirm you wrote the message below';
  }

  @override
  String get signatureAskConfirm => 'Sign';

  @override
  String get settingsSignaturePolicy => 'Signature requests';

  @override
  String get settingsSignaturePolicyHint =>
      'How to answer when a contact asks you to prove you wrote a message';

  @override
  String get screenLockTitle => 'Locked';

  @override
  String screenLockWait(int seconds) {
    return 'Too many attempts. Try again in $seconds s';
  }

  @override
  String get settingsScreenLock => 'Lock the screen in the background';

  @override
  String get settingsScreenLockSaveFailed =>
      'Could not save the screen lock setting. The previous setting is still active.';

  @override
  String get settingsScreenLockHint =>
      'Ask for the password again after the app has been away. Messages keep arriving and notifications keep working — only the screen is covered.';

  @override
  String get screenLockOff => 'Off';

  @override
  String get screenLockImmediately => 'Immediately';

  @override
  String get screenLockOneMinute => 'After 1 minute';

  @override
  String get screenLockFiveMinutes => 'After 5 minutes';

  @override
  String get screenLockFifteenMinutes => 'After 15 minutes';

  @override
  String get settingsApiTitle => 'Automation API';

  @override
  String get settingsApiHint =>
      'Off. Local REST API for bots/scripts (localhost only)';

  @override
  String get settingsApiReadOnly => 'Read-only';

  @override
  String get settingsApiReadOnlyHint =>
      'Reads and events only — writes (send, calls) are refused';

  @override
  String get settingsApiAddToken => 'Add token';

  @override
  String get settingsApiTokenName => 'Token name (e.g. bot)';

  @override
  String get settingsApiFileFolders => 'Allowed folders';

  @override
  String get settingsApiFileFoldersHint =>
      'This token can send files only from these folders. With none, sending a local file is refused.';

  @override
  String get settingsApiFileFoldersNone =>
      'No folders — local file sending is off';

  @override
  String get settingsApiAddFolder => 'Add a folder';

  @override
  String get settingsApiRevoke => 'Revoke';

  @override
  String get settingsApiCopyToken => 'Copy token';

  @override
  String get settingsCommunication => 'Communication';

  @override
  String get settingsP2PPolicy => 'P2P policy';

  @override
  String get inviteYggShare => 'Include my Yggdrasil address';

  @override
  String get inviteYggShareHint =>
      'Anyone with this QR code or link can see your address and try to connect directly.';

  @override
  String get inviteYggConnect => 'Connect via Yggdrasil?';

  @override
  String get inviteYggConnectHint =>
      'The recipient will see your Yggdrasil address. Only continue with an invitation you trust. For a pending greeting, xVeil can retry this address for up to seven days.';

  @override
  String get yggdrasilP2PDenied =>
      'This profile blocks P2P. xVeil will not share a Yggdrasil address.';

  @override
  String get yggdrasilSystemReady =>
      'xVeil can share the system Yggdrasil address with contacts allowed to use P2P. All identities on this node share that address. Reachability has not been tested.';

  @override
  String get yggdrasilSystemUnavailable =>
      'No system Yggdrasil address is active in xVeil. Check the system node and reopen this profile.';

  @override
  String get yggdrasilSystemRestart =>
      'Reopen this profile to close the xVeil port on the system Yggdrasil address and end existing connections.';

  @override
  String get meshNeighbours => 'Routing neighbours';

  @override
  String get meshAutomatic => 'Automatic';

  @override
  String get meshOnly => 'Only my neighbours';

  @override
  String get meshMixed => 'My neighbours first';

  @override
  String get meshDisclosure =>
      'With Mainline DHT enabled, anyone can suggest a neighbour. Its key is learned on first connection. DHT nodes and neighbours see your IP.';

  @override
  String get meshPrivate =>
      'Only your pinned neighbours, without public discovery. Restart xVeil after saving.';

  @override
  String get meshAddress =>
      'Up to 8 public TCP addresses, one per line. Use IPv4:port#key with a 64-digit lowercase hexadecimal public key.';

  @override
  String get meshInvalid => 'Check the address, port and public key.';

  @override
  String get yggdrasilSystemOnly => 'Use system Yggdrasil';

  @override
  String get yggdrasilEmbeddedHint =>
      'The built-in node starts with this profile when P2P is allowed. Its routing neighbour sees your IP address. Permitted contacts see this profile’s Yggdrasil address. Restart xVeil after changing modes.';

  @override
  String get yggdrasilConnected =>
      'Connected to a Yggdrasil neighbour. Reconnecting to a contact after their device restarts can take over a minute.';

  @override
  String get yggdrasilWaiting =>
      'xVeil automatically retries the connection to the Yggdrasil neighbour. Your mesh address stays hidden until connected.';

  @override
  String get yggdrasilStopped =>
      'The built-in node is stopped. Check P2P permissions and reopen the profile.';

  @override
  String get yggdrasilEmbeddedMissing =>
      'The built-in node is unavailable in this build. You can explicitly select system Yggdrasil to share the system node address.';

  @override
  String get inviteYggUnavailable =>
      'Check the invitation, Yggdrasil and P2P permissions for this contact.';

  @override
  String get yggdrasilHint =>
      'Requires system Yggdrasil and P2P permission. Contacts allowed to use P2P can see the Yggdrasil node address. Different xVeil identities on the same node share this address. Restart xVeil after changing this setting.';

  @override
  String get yggdrasilError => 'Could not read or save the Yggdrasil setting.';

  @override
  String get settingsP2PPolicyNotSaved =>
      'Applied for now, but it could not be saved — it will go back after a restart';

  @override
  String get settingsP2PPolicyHint =>
      'Allows direct transport for calls, large media, files, and device-to-device exchange when both sides consent.';

  @override
  String get settingsP2PPolicyAnonymousHint =>
      'P2P is disabled while this identity uses anonymous routing.';

  @override
  String get p2pPolicyAllowAll => 'Allow everyone';

  @override
  String get p2pPolicyContacts => 'Allow contacts';

  @override
  String get p2pPolicySelected => 'Only selected contacts';

  @override
  String get p2pPolicyDenied => 'Deny';

  @override
  String get signaturePolicyAsk => 'Ask each time';

  @override
  String get signaturePolicyAuto => 'Sign automatically';

  @override
  String get signaturePolicyRefuse => 'Always refuse';

  @override
  String get settingsKeepNodeBackground => 'Keep running in background';

  @override
  String get settingsKeepNodeBackgroundHint =>
      'Receive messages with the window closed. Your session stays in memory and xVeil checks sign-in when you reopen it. Android shows a persistent notification and battery use may increase.';

  @override
  String get settingsFolderPanel => 'Folders panel';

  @override
  String get settingsFolderPanelHint => 'Where chat folders are shown';

  @override
  String get folderPanelLeft => 'Left drawer';

  @override
  String get folderPanelRight => 'Right drawer';

  @override
  String get folderPanelTop => 'Top bar';

  @override
  String get mute30m => '30 minutes';

  @override
  String get mute1h => '1 hour';

  @override
  String get mute8h => '8 hours';

  @override
  String get mute3d => '3 days';

  @override
  String get mute1w => '1 week';

  @override
  String get mute1mo => '1 month';

  @override
  String get muteForever => 'Until I turn it back on';

  @override
  String get muteCustom => 'Custom…';

  @override
  String get muteCustomTitle => 'Mute for how long?';

  @override
  String get muteHoursSuffix => 'hours';

  @override
  String get chatMenuCommunicationSettings => 'Communication settings';

  @override
  String get chatRouteTitle => 'Chat connections';

  @override
  String get chatRouteRefresh => 'Check again';

  @override
  String get chatRouteOffline =>
      'No default network. Local links may still work.';

  @override
  String get chatRouteInternet => 'The system confirmed internet access.';

  @override
  String get chatRouteUnverified =>
      'The system could not confirm internet access on this network.';

  @override
  String get chatRouteAttached => 'Network connected. Internet access unknown.';

  @override
  String get chatRouteUnknown => 'Network status unavailable.';

  @override
  String get chatRouteDirect => 'Direct connection with this contact.';

  @override
  String get chatRouteFilesDenied =>
      'Your P2P settings block direct file transfers in this chat.';

  @override
  String get chatRouteFilesUnknown =>
      'Could not check P2P permission for direct file transfers.';

  @override
  String get chatRouteYgg => 'Direct connection over Yggdrasil.';

  @override
  String get chatRouteNoDirect => 'No direct connection with this contact.';

  @override
  String get chatRoutePeersUnknown =>
      'Could not check direct connections or Veil relays.';

  @override
  String get chatRouteRelay => 'Connected to a Veil relay.';

  @override
  String get chatRouteNoRelay => 'No Veil relay connected.';

  @override
  String get chatRouteRelayUnknown =>
      'A connected node has not reported its relay capability.';

  @override
  String get chatRouteNostrOff => 'Nostr fallback is off for this chat.';

  @override
  String get chatRouteNostrScope =>
      'Nostr can carry private texts, receipts and temporary relay invitations. Calls and file transfers need a separate connection.';

  @override
  String get chatRouteGroupsOn =>
      'You allow group and channel updates, attachment requests and availability notices over Nostr. Your contact must enable this too. Files travel separately.';

  @override
  String get chatRouteGroupsOff =>
      'Group and channel messages over Nostr are off for this contact.';

  @override
  String get chatRouteEndpointUnknown =>
      'Could not check P2P permission for address exchange over Nostr.';

  @override
  String get chatRouteEndpointsOn =>
      'You allow address exchange over Nostr. A direct connection needs P2P consent on both sides and a reachable address.';

  @override
  String get chatRouteEndpointsOff =>
      'Address exchange over Nostr is off. A direct connection needs another way to find the contact’s address.';

  @override
  String get chatRouteNostrWaiting =>
      'Nostr configured. No successful response in the last minute.';

  @override
  String get chatRouteNostrRejected =>
      'All selected Nostr relays rejected the last publication. Check the relay settings in this chat.';

  @override
  String get chatRouteNostrPreparationFailed =>
      'xVeil could not prepare the latest publication for Nostr. It did not reach the relays.';

  @override
  String get chatRouteNostrUnconfirmed =>
      'No Nostr relay confirmed the last publication. Queued messages will retry automatically.';

  @override
  String get chatRouteNostrReply =>
      'A Nostr relay responded successfully in the last minute.';

  @override
  String get chatRouteNostrPausedDirect =>
      'Nostr is paused while this contact is connected directly.';

  @override
  String get chatRouteNostrPausedRelay =>
      'Nostr is paused because this chat uses it only when no Veil relay is connected.';

  @override
  String get chatRouteNostrPausedUnknown =>
      'Nostr is paused until xVeil can rule out a connected Veil relay. This chat does not allow parallel use.';

  @override
  String get chatRouteNostrUnknown => 'Could not check Nostr fallback.';

  @override
  String get chatRouteNoPath =>
      'xVeil retries queued texts automatically. Ask someone you trust for a temporary relay invitation.';

  @override
  String get chatRouteReceipt =>
      'Only the recipient confirms delivery. xVeil retries queued texts automatically.';

  @override
  String get deviceRouteTitle => 'Sync connection';

  @override
  String get deviceRouteDirect =>
      'There is a direct connection to this device.';

  @override
  String get deviceRouteAbsent => 'No direct connection to this device.';

  @override
  String get deviceRouteOff => 'Nostr address exchange is off for this device.';

  @override
  String get deviceRouteUnverified =>
      'Unable to confirm permission to exchange addresses with this device.';

  @override
  String get deviceRouteDenied =>
      'P2P permission is required for address exchange. Check your privacy settings.';

  @override
  String get deviceRouteMesh =>
      'Yggdrasil is unavailable. Check the network and reopen the profile if you changed the node settings.';

  @override
  String get deviceRoutePaused =>
      'Address exchange via Nostr is paused while an existing connection takes priority.';

  @override
  String get deviceRouteRejected =>
      'Nostr relays rejected the last address update. Check the relays selected for this device.';

  @override
  String get deviceRouteUnconfirmed =>
      'No Nostr relay confirmed the last address update for this device.';

  @override
  String get deviceRoutePreparationFailed =>
      'xVeil could not prepare the signed address for publication via Nostr.';

  @override
  String get deviceRouteScope =>
      'For this pair, Nostr can only exchange signed addresses. File and note contents need a direct connection or a route through Veil. A connection alone does not confirm sync.';

  @override
  String get deviceRouteWaiting =>
      'No connection for file and note contents is visible. Check that the other device is online.';

  @override
  String get nostrDeviceTitle => 'Device addresses via Nostr';

  @override
  String get nostrDeviceHelp =>
      'Enable P2P and Yggdrasil on both devices. Create a code on one and paste it on the other. Enter at least one shared wss:// relay. Nostr carries only encrypted, signed addresses. Files and notes travel directly.';

  @override
  String get nostrDevicePrivacy =>
      'Share the code privately. Anyone with it can read the pair’s addresses, including IPs and ports. The relay sees your IP, event times and sizes.';

  @override
  String get nostrDeviceCode => 'Private device code';

  @override
  String get nostrDeviceAllow => 'Allow address exchange';

  @override
  String get nostrDeviceConflict =>
      'A Nostr chat is configured for this device. Remove that setting in the chat first.';

  @override
  String get nostrChatTitle => 'Nostr fallback';

  @override
  String get nostrChatNoCache =>
      'Contact certificates have expired or could not be confirmed. Connect directly to your contact in Veil. xVeil will try to refresh the certificates automatically.';

  @override
  String get volTitle => 'Temporary relay';

  @override
  String get volReusable => 'Reusable relay identity';

  @override
  String get volSingle => 'One-time identity · new ID on every start';

  @override
  String get volReuseHelp =>
      'The key stays in the encrypted profile on this device. Later starts are faster. Peers can link your sessions and IP addresses by ID. Switching this off keeps the saved key.';

  @override
  String get volCreate => 'Create and use';

  @override
  String get volRotate => 'Replace relay identity';

  @override
  String get volRotateHelp =>
      'The relay ID will change. Send a new invitation to anyone using the old one. Cancelling preparation keeps the previous key.';

  @override
  String get volSaveHelp =>
      'Connect external power. Creating the key can take over 15 minutes. The relay will stay off.';

  @override
  String get volSaved => 'Saved relay ID selected. The relay is off.';

  @override
  String get volModeFailed => 'Could not read the relay identity setting.';

  @override
  String get volIdle => 'Use an invitation or help others during an outage.';

  @override
  String get volPrepare => 'Prepare in advance';

  @override
  String get volPrepareHelp =>
      'Preparing a new identity can take over 15 minutes. Plug in to prepare while Veil is online. This opens no port. The identity stays in memory for up to one hour or until you close this profile.';

  @override
  String get volReady => 'Identity ready for one start. The relay is off.';

  @override
  String get volDiscard => 'Discard identity';

  @override
  String get volStarting => 'Starting the relay…';

  @override
  String get volPreparing =>
      'Creating a relay identity. If you cancel, computation may continue until setup finishes.';

  @override
  String get volRunning =>
      'Relay active. Share the invitation with both contacts.';

  @override
  String get volReturning =>
      'Regular relay detected. Stopping after 30 seconds of stable service.';

  @override
  String get volStopping => 'Stopping…';

  @override
  String get volPower =>
      'Relay off. Connect external power and disable power saving.';

  @override
  String get volRestored => 'A regular relay is available.';

  @override
  String get volExpired => 'Relay session ended.';

  @override
  String get volFailed => 'Action failed. Check the network and retry.';

  @override
  String get volStopFailed => 'Shutdown unconfirmed. Quit xVeil.';

  @override
  String get volStop => 'Stop relay';

  @override
  String get volShare =>
      'Recipients need access to this address. Copying clears the entire clipboard after 45 seconds.';

  @override
  String get volHandover => 'Link relays when service returns';

  @override
  String get volHandoverHelp =>
      'For this session only. The temporary relay will connect to one returning regular relay to forward messages. That relay will see your IP and relay ID.';

  @override
  String get volHost =>
      'Choose a reachable IP. Peers see this IP. Requires external power. Up to 8 sessions. Average limit of 1024 kbit/s each way, excluding overhead. Short bursts may exceed it. Serves Veil DHT without mail storage or internet exit.';

  @override
  String get volNoAddress => 'No suitable address. Reopen to retry.';

  @override
  String get volStart => 'Run for up to 15 minutes';

  @override
  String get volTrust =>
      'Only use a trusted invitation. Check the IP and ID. The relay sees your IP. Connection attempts can repeat until node restart.';

  @override
  String get volLink => 'Relay invitation';

  @override
  String get volInvalid => 'Invalid invitation';

  @override
  String get volBridge => 'Link two temporary relays';

  @override
  String get volBridgeHelp =>
      'If each group has its own relay, link them from one side. The other relay sees your IP and relay ID. Your relay can retry this one destination until it stops.';

  @override
  String get volBridgeRegistered =>
      'Your relay registered the invitation. Check delivery to the other group.';

  @override
  String get volJoin => 'Connect to this relay';

  @override
  String get volFind => 'Find this contact’s relay';

  @override
  String get volSend => 'Send my relay address to this contact';

  @override
  String get volDisclosure =>
      'This contact will see your IP and relay ID. The invitation expires when the lease ends (up to 15 minutes). Nostr relays may retain the encrypted copy longer.';

  @override
  String get volSent =>
      'Nostr accepted the encrypted invitation. Ask your contact to search here.';

  @override
  String get volNone =>
      'No valid invitation found. Check your Nostr settings or try again.';

  @override
  String get volCheck =>
      'Check the IP and ID before connecting. The relay will see your IP. Your node may retry until restarted.';

  @override
  String get volUnreachable =>
      'Share a direct invitation from temporary relay settings and wait for a different identity to connect.';

  @override
  String get volConnected => 'Connected to the verified temporary relay.';

  @override
  String get volPending =>
      'Connection unconfirmed. The node may retry until restarted.';

  @override
  String get nostrChatHelp =>
      'While Veil is available, create a code and share it with your contact in a secure chat. Save the same code and at least one common relay on both devices. Valid contact certificates are required.';

  @override
  String get nostrChatGroups => 'Groups and communities over Nostr';

  @override
  String get nostrChatGroupsHelp =>
      'Enable on both sides. Relays carry encrypted group and channel updates, attachment requests and availability notices. Between your linked devices they also carry encrypted cloud metadata. Relays see sizes and timing. Files travel separately. xVeil can keep an extra connection to each relay open for up to 30 seconds to receive replies.';

  @override
  String get nostrChatEndpoints => 'Arrange P2P over Nostr';

  @override
  String get nostrChatEndpointsHelp =>
      'Allow P2P and enable this setting on both sides. Your contact can learn your IP addresses and ports. The relay receives a sealed offer. A reachable address is required. When address exchange is allowed, xVeil may stay connected to each selected relay between polls to receive address requests.';

  @override
  String get nostrChatAlongside =>
      'Use Nostr even when Veil relays are available';

  @override
  String get nostrChatAlongsideHelp =>
      'Enable on both sides if Veil relays are reachable but messages do not arrive. Until you have a direct connection to your contact, xVeil will also send and receive messages via Nostr.';

  @override
  String get nostrChatPrivacy =>
      'When using Nostr, the selected relays see your IP address, timing, size and chat label. They may retain encrypted data. The code includes both participants’ IDs.';

  @override
  String get nostrChatCode => 'Chat code';

  @override
  String get nostrChatCreate => 'Create code';

  @override
  String get nostrChatRelays => 'Up to four wss:// addresses, one per line';

  @override
  String get nostrChatError =>
      'Could not save this setting. Check the code, relay addresses and available settings space.';

  @override
  String get chatMenuP2P => 'P2P connection';

  @override
  String get contactP2PFollowGlobal => 'Follow global policy';

  @override
  String get contactP2PAllow => 'Allow';

  @override
  String get contactP2PDeny => 'Deny';

  @override
  String get contactP2PHint =>
      'Allow lets messages and calls with this contact take a direct route: much faster, and it shows them your IP address. Anything else keeps the conversation on the relay path. Messages are delivered either way.';

  @override
  String get chatMenuAllowPeerDelete => 'Let this contact delete at me';

  @override
  String get chatMenuAllowPeerDeleteHint =>
      'When on, their unsend removes your copy of that message too. Clearing a whole chat is a separate setting.';

  @override
  String get chatMenuUnblock => 'Unblock';

  @override
  String get chatMenuClearHistory => 'Clear history';

  @override
  String get chatMenuDeleteConversation => 'Delete conversation';

  @override
  String get chatClearHistoryTitle => 'Clear history?';

  @override
  String get chatClearHistoryBody =>
      'Every message in this chat is erased here and on your other devices, and the other person is asked to erase their copy too. The contact stays, so you can keep messaging.';

  @override
  String get chatClearHistoryConfirm => 'Clear';

  @override
  String get chatMsgInfo => 'Message info';

  @override
  String get chatMsgHistory => 'Edit history';

  @override
  String get chatHistoryEmpty => 'No earlier versions';

  @override
  String get chatHistoryOriginal => 'Original';

  @override
  String get chatHistoryEdited => 'Edited';

  @override
  String get msgInfoId => 'ID';

  @override
  String get msgInfoTime => 'Time';

  @override
  String get msgInfoClaimedSentAt => 'Sender’s clock (unverified)';

  @override
  String get msgInfoReceivedAt => 'Received on this device';

  @override
  String get msgInfoDirection => 'Direction';

  @override
  String get msgInfoStatus => 'Status';

  @override
  String get msgInfoFile => 'File';

  @override
  String get msgInfoSize => 'Size';

  @override
  String get msgInfoAuthor => 'Author';

  @override
  String get msgInfoSeq => 'Sequence';

  @override
  String get msgInfoEdited => 'Edited';

  @override
  String get msgInfoYes => 'Yes';

  @override
  String get chatMsgCopyMeta => 'Copy with metadata';

  @override
  String get chatMsgReply => 'Reply';

  @override
  String get chatMsgForward => 'Forward';

  @override
  String get chatMsgSelect => 'Select';

  @override
  String get chatMsgDelete => 'Delete';

  @override
  String get chatMsgDeleteTitle => 'Delete messages?';

  @override
  String get chatReplyingTo => 'Replying to';

  @override
  String get chatQuoteUnavailable => 'Quoted message';

  @override
  String get chatFileLabel => 'File';

  @override
  String get chatForwarded => 'Forwarded';

  @override
  String chatForwardResult(int retained, int total, int unconfirmed) {
    return 'Saved $retained of $total in the destination chat. Network submission unconfirmed: $unconfirmed.';
  }

  @override
  String get chatForwardPrepareFailed =>
      'Could not prepare forwarding. Nothing was forwarded.';

  @override
  String get chatYou => 'you';

  @override
  String chatForwardedFrom(String name) {
    return 'Forwarded from $name';
  }

  @override
  String get chatForwardTo => 'Forward to';

  @override
  String chatMsgDeleteSelectedBody(int count) {
    return 'Delete $count selected message(s)?';
  }

  @override
  String get dirIncoming => 'Received';

  @override
  String get dirOutgoing => 'Sent';

  @override
  String get msgStatusSending => 'Sending…';

  @override
  String get msgStatusSent => 'Sent';

  @override
  String get msgStatusDelivered => 'Delivered';

  @override
  String get msgStatusFailed => 'Failed';

  @override
  String get identityPickerTitle => 'Choose an identity';

  @override
  String get identityPickerSubtitle =>
      'This vault holds several identities — pick one to act as.';

  @override
  String get networkTitle => 'Overlay network';

  @override
  String get networkMeteredEconomyTitle => 'Save data on metered networks';

  @override
  String get networkMeteredEconomyDescription =>
      'Stops extra background discovery when three relays can receive for you. Turn off to use the normal discovery target.';

  @override
  String get reachOffline => 'No connection to other Veil nodes';

  @override
  String get reachCannotBeReached => 'Connected · Invitations may be delayed';

  @override
  String get localIpcFailureTitle => 'Connection to the local node interrupted';

  @override
  String get localIpcFailureDetail =>
      'Network peers may still be connected, but the app cannot use one or more local channels.';

  @override
  String get localIpcRecover => 'Reconnect local node';

  @override
  String get localIpcRecoverConfirm =>
      'Restarting the local node may interrupt active calls and transfers. Stored messages and files are kept.';

  @override
  String get localIpcRecoveryFailed =>
      'Could not reconnect the local node. Try again later.';

  @override
  String get localIpcChat => 'Chats';

  @override
  String get localIpcCalls => 'Call signaling';

  @override
  String get localIpcMailbox => 'Offline mailbox';

  @override
  String get localIpcCloud => 'Cloud access';

  @override
  String get localIpcMedia => 'Call media';

  @override
  String get localIpcSibling => 'Device synchronization';

  @override
  String get localIpcIdle => 'inactivity timeout';

  @override
  String get localIpcCapacity =>
      'direct stream limit reached; using alternative transfer';

  @override
  String get localIpcFiles => 'File transfers';

  @override
  String get localIpcEof => 'local channel closed';

  @override
  String get localIpcIo => 'local I/O error';

  @override
  String get localIpcProtocol => 'local protocol error';

  @override
  String get localIpcWriter => 'local sender stopped';

  @override
  String get localIpcQueue => 'local queue refused reliable data';

  @override
  String get reachNodeDown => 'The node is not running — tap to see why';

  @override
  String get reachNoRoute => 'No way into the network — tap to choose one';

  @override
  String get networkStatusConnected => 'Connected';

  @override
  String get networkStatusConnecting => 'Connecting…';

  @override
  String get networkStatusOffline => 'Offline';

  @override
  String networkPeers(int count) {
    return '$count peers';
  }

  @override
  String get settingsTitle => 'Settings';

  @override
  String get settingsStorage => 'Storage & spaces';

  @override
  String get settingsStorageCompact => 'Compact storage';

  @override
  String get settingsStorageCompactBody =>
      'Reclaim unused space — the app reopens. Compaction keeps only the identities whose passwords you give it, so the next step asks you to name every one in this container. Anything left unnamed is dropped.';

  @override
  String settingsStorageReclaimable(String size) {
    return '$size of it can be reclaimed by compacting';
  }

  @override
  String settingsStorageBloatTitle(String size) {
    return 'Compacting would free about $size';
  }

  @override
  String get settingsStorageBloatBody =>
      'Most of this file is padding left over from earlier writes — normal for this storage, but it never shrinks on its own. Compact it when convenient.';

  @override
  String get settingsStorageCompactDone => 'Reclaimed';

  @override
  String get settingsStorageCompactFailed => 'Couldn\'t compact storage';

  @override
  String get settingsStorageCompactRepairIncomplete =>
      'Storage was not compacted because checking identities and updating their list did not finish. The original storage is unchanged. Try again.';

  @override
  String get settingsStorageAutoCompact => 'Auto-compact on unlock';

  @override
  String get settingsStorageAutoCompactBody =>
      'Compact automatically when the container bloats. Keeps only the identity you unlock with, so turn it on only while this is the only identity here — if another one is ever added, this turns itself off.';

  @override
  String get settingsStorageAutoCompactConfirmTitle =>
      'Only this identity lives here?';

  @override
  String get settingsStorageAutoCompactConfirmBody =>
      'Automatic compaction rewrites the container keeping only the identity you unlocked with. Anything else it holds — a second identity, a decoy master, a space opened by a different password — is deleted by that rewrite, without asking and with no way back.\n\nThis app cannot check: a deniable container is built so that it cannot see what it has not been given the password to. Only you know.';

  @override
  String get settingsStorageAutoCompactConfirmAction =>
      'It is the only one — turn on';

  @override
  String get settingsCompactOffer => 'Offer to compact';

  @override
  String get settingsCompactOfferHint =>
      'Notice when a lot of the container is dead padding and offer to reclaim it. The offer asks for every identity’s password first, so nothing hidden is lost.';

  @override
  String get settingsCompactOfferPeriod => 'Ask no more often than';

  @override
  String get settingsCompactOfferThreshold =>
      'Only when this much would come back';

  @override
  String get compactOfferTitle => 'Reclaim storage space?';

  @override
  String compactOfferBody(String now, String after) {
    return 'This container is $now, and about $after of it is live data. Compacting rewrites it without the dead padding.';
  }

  @override
  String get compactOfferApprox =>
      'At least this much — other identities in this container are counted as dead until you unlock them below.';

  @override
  String get compactOfferPasswordsHint =>
      'Enter the password of EVERY identity in this container. Anything left unlocked here is deleted by the compaction.';

  @override
  String get compactOfferPassword => 'Identity password';

  @override
  String get compactOfferAdd => 'Unlock and keep';

  @override
  String get compactOfferUnknown => 'That password does not open anything here';

  @override
  String get compactOfferAlready => 'Already on the list';

  @override
  String get compactOfferKeeping => 'Will be kept';

  @override
  String compactOfferMasterOnly(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count identities',
      one: 'identity',
    );
    return 'This password keeps this space only. The $_temp0 under it have their own passwords — enter each, or they are deleted.';
  }

  @override
  String get compactOfferStillNeeded => 'Still to unlock, or they are deleted:';

  @override
  String get compactOfferRun => 'Compact now';

  @override
  String settingsCompactOfferDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count days',
      one: '1 day',
    );
    return '$_temp0';
  }

  @override
  String get settingsStorageLeanPadding => 'Save storage space';

  @override
  String get settingsStorageLeanPaddingBody =>
      'Enabled by default: future writes use less padding, so the container grows much less. Turn off for stronger size-change masking. Applies after the app reopens.';

  @override
  String get settingsStoragePasswordHint => 'Your password';

  @override
  String get settingsAppearance => 'Appearance';

  @override
  String get settingsAbout => 'About';

  @override
  String chatSenderIdentity(String name) {
    return 'Sending as · $name';
  }

  @override
  String get settingsConnectionTitle => 'Connection';

  @override
  String get settingsConnectionHint =>
      'Network status, peer discovery and routing';

  @override
  String get settingsLocalSection => 'On this device';

  @override
  String get settingsIdentitySection => 'Selected identity';

  @override
  String get settingsPeerPrivacy => 'Direct connections and signatures';

  @override
  String get settingsStorageTuning => 'Cleanup reminders and container padding';

  @override
  String get settingsAdvanced => 'Advanced';

  @override
  String get settingsAdvancedHint => 'Nodes, routing and diagnostics';

  @override
  String get updateSectionTitle => 'Updates';

  @override
  String get desktopChannel => 'Desktop updates';

  @override
  String get desktopLauncher =>
      'Open xVeil via xveil-start to enable automatic updates.';

  @override
  String get desktopTrust =>
      'GitHub sees your IP. Only releases signed by the developer can be installed. Restart with the Update button.';

  @override
  String get desktopDht =>
      'Download verified archives from peers via public DHT (reveals your IP)';

  @override
  String get desktopAuto => 'Automatically download updates from GitHub';

  @override
  String get desktopRestart => 'Update';

  @override
  String get desktopBusy =>
      'Finish calls and file transfers before restarting.';

  @override
  String get desktopPaused => 'Updates paused in anonymous mode';

  @override
  String get updateCheckSwitch => 'Check for updates';

  @override
  String get updateCheckHint =>
      'Asks github.com once a day whether a newer xVeil exists. The request tells GitHub that this device runs xVeil, and from what address.';

  @override
  String get updateCheckChoiceNotSaved =>
      'This choice could not be saved and will be back after a restart.';

  @override
  String get updateCheckNow => 'Check now';

  @override
  String get updateChecking => 'Checking…';

  @override
  String get updateUpToDate => 'You have the latest release';

  @override
  String get updateCouldNotCheck => 'Could not check for updates';

  @override
  String updateAvailable(Object version) {
    return 'Version $version is available';
  }

  @override
  String get updateOpenRelease => 'Open the release page';

  @override
  String get updateNotChecked => 'Not checked yet';

  @override
  String get settingsLanguage => 'Language';

  @override
  String get settingsLockNow => 'Lock now';

  @override
  String get settingsSwitchIdentity => 'Switch identity';

  @override
  String get identitySelectionUnreadable =>
      'Could not read the selected identity’s profile. Try again.';

  @override
  String get identitySelectionDamaged =>
      'The selected identity’s profile is damaged.';

  @override
  String get settingsAddIdentity => 'Add identity';

  @override
  String get settingsFiles => 'Files';

  @override
  String get settingsFilesHint => 'Auto-download limit & blocked types';

  @override
  String get fileSettingsTitle => 'File downloads';

  @override
  String get fileAutoLimit => 'Auto-download up to';

  @override
  String get fileAutoLimitHint =>
      'Bigger files are offered — you choose whether to download.';

  @override
  String get fileAlwaysAsk => 'Always ask';

  @override
  String get fileBlockedTitle => 'Never auto-download these types';

  @override
  String get fileBlockedHint =>
      'These always wait for your tap (e.g. apk, exe), even when small.';

  @override
  String get fileAddType => 'Add type';

  @override
  String get fileTypeHint => 'Extension, e.g. apk';

  @override
  String get fileDownloadTitle => 'Download file';

  @override
  String get fileSaveEncrypted => 'Encrypted storage';

  @override
  String get fileSaveEncryptedHint => 'Kept in the app, encrypted on disk';

  @override
  String get fileSavePlain => 'Save to disk (unencrypted)';

  @override
  String get fileSavePlainHint => 'A plain file you choose — not protected';

  @override
  String get fileSavePlainWarn =>
      'This file will be saved UNENCRYPTED on disk. Anyone with access to the device can read it. Continue?';

  @override
  String get fileSavePlainConfirm => 'Save unencrypted';

  @override
  String get fileLargeMode => 'Large files';

  @override
  String get fileLargeModeHint =>
      'When you download a file too big for the hidden volume';

  @override
  String get fileLargeModeAsk => 'Ask each time';

  @override
  String get fileCustomSize => 'Custom…';

  @override
  String get fileSizeMb => 'Size in MB';

  @override
  String get fileDownloading => 'Downloading';

  @override
  String get fileRequestingResend => 'Requesting the file from the sender…';

  @override
  String get fileResuming => 'Resuming…';

  @override
  String get fileDownloadPaused => 'Download paused';

  @override
  String get fileDownloadResumeAction => 'Continue downloading';

  @override
  String get fileDownloadCancelSaveFailed =>
      'Download stopped. xVeil could not save the cancellation. The download may resume after a restart.';

  @override
  String get fileGoneAskResend =>
      'The sender no longer has this file — ask them to send it again.';

  @override
  String get addTabNew => 'New';

  @override
  String get addTabExisting => 'Existing';

  @override
  String get addTabCertificate => 'Certificate';

  @override
  String get addExistingInfo =>
      'Use the identity’s own password to add it from this device. Chats and settings stay in place.';

  @override
  String get addSpaceLabel => 'Name in this space';

  @override
  String get addSpaceAttach => 'Add to space';

  @override
  String get addDifferentPasswords =>
      'Use different passwords for the identity and space.';

  @override
  String get addIdentityTitle => 'Add identity';

  @override
  String get addIdentitySubtitle =>
      'Create an identity with its own password. The space password opens all identities in the space.';

  @override
  String get addIdentityCurrentName => 'Name for your current identity';

  @override
  String get addIdentityNewName => 'New identity name';

  @override
  String get addIdentityNewPassword => 'New identity password';

  @override
  String get addIdentityMasterPassword => 'Space password';

  @override
  String get addIdentityMasterHint =>
      'Set a space password the first time you add an identity. Use it again for later additions. It must differ from each identity password.';

  @override
  String get addIdentityCreate => 'Create';

  @override
  String get addIdentityIncomplete => 'Fill in every field.';

  @override
  String get addIdentityClash =>
      'Could not add the identity. Check the names and passwords for the identities and space.';

  @override
  String get addIdentityWorking => 'Adding identity…';

  @override
  String get addIdentityAnonymous => 'Route anonymously';

  @override
  String get addIdentityAnonymousHint =>
      'Hide this identity\'s network activity through veil\'s overlay so it can\'t be linked to your other identities. Slower.';

  @override
  String get settingsKeepAllOnline => 'Keep all identities online';

  @override
  String get settingsKeepAllOnlineHint =>
      'Run every identity\'s node at once so switching is instant and none goes offline (the default). Turn off for strict unlinkability — an observer may link always-on identities by their shared device. Mark sensitive identities to route anonymously.';

  @override
  String get themeTitle => 'Appearance';

  @override
  String get themeSubtitle => 'Pick a look, or bring one of your own';

  @override
  String get themeBuiltIn => 'That come with xVeil';

  @override
  String get themeYours => 'Yours';

  @override
  String get themeImport => 'Add a theme somebody sent';

  @override
  String get themeImportHint =>
      'Paste the text that starts with xveil-theme:v1:';

  @override
  String get themeImportBad => 'That is not an xVeil theme.';

  @override
  String get themeShare => 'Copy this theme to share it';

  @override
  String get themeShared =>
      'Copied. Paste it into a chat and it arrives as a theme, ready to put on with one tap.';

  @override
  String get themeMake => 'Make one';

  @override
  String get themeMakeName => 'Name it';

  @override
  String get themeMakeDark => 'Dark';

  @override
  String get themeMakeColour => 'Colour';

  @override
  String get themeMakeSave => 'Use this theme';

  @override
  String get themeMakeBackground => 'Background';

  @override
  String get themeMakeBackgroundFromSeed => 'From the colour';

  @override
  String get themeBackgroundSafety =>
      'Pick any background you like. Text and warnings are moved as little as they must be to stay readable on it — that part is not yours or anyone else’s to set.';

  @override
  String get themeRemove => 'Remove';

  @override
  String get themeSafety =>
      'A theme chooses a colour and light or dark, and nothing else. It cannot decide what a warning looks like — the colours of everything else are derived from yours, so a theme from a stranger can make the app unfamiliar but not misleading.';

  @override
  String get themeInChat => 'A theme';

  @override
  String get themeInChatUse => 'Use this theme';

  @override
  String get themeInChatInUse => 'In use now';

  @override
  String get themeInChatSafety =>
      'Colours only. A theme cannot change what a warning looks like.';

  @override
  String get themeInChatSampleTheirs => 'How does this look?';

  @override
  String get themeInChatSampleMine => 'Like this.';

  @override
  String get themeInChatSampleWarning => 'A warning looks like this';

  @override
  String get avatarHelpTitle => 'Profile photo';

  @override
  String get settingsRecoverySaved => 'Certificate exported on this device';

  @override
  String get settingsRecoveryCheck => 'Certificate export not confirmed';

  @override
  String get settingsRecoveryNeedsCopy => 'The 24 words alone are not enough';

  @override
  String get settingsRecoveryWords => 'Recover with 24 words';

  @override
  String get settingsRecoveryBackupNeeded => 'Backup needed';

  @override
  String get settingsRecoveryUnknown => 'Could not verify the recovery method';

  @override
  String get batteryWarning => 'High battery use';

  @override
  String get batteryMining =>
      'Turn off background proof of work for this identity. The node will restart and briefly disconnect.';

  @override
  String get batteryNickname =>
      'Stop mining for the nickname. To finish later, restart the calculation in nickname settings.';

  @override
  String get batteryOptimize => 'Optimize';

  @override
  String get batteryWaitForCall => 'Try again after the call ends.';

  @override
  String get batteryFailed =>
      'Could not disable background computation. Please try again.';

  @override
  String get settingsMiningConfirm => 'Enable background computation?';

  @override
  String get settingsMiningDetails =>
      'This device will look for a stronger proof of work for this identity. Everyday use of xVeil does not require this, and faster connections are not guaranteed.\n\nThe node will restart. Computation uses CPU and drains the battery faster.';

  @override
  String get settingsMiningEnable => 'Enable';

  @override
  String get settingsRecoveryTitle => 'Restoring this identity';

  @override
  String get settingsRecoveryByCertificate =>
      'To restore this identity, keep its certificate and its recovery code or password, if required.';

  @override
  String get settingsRecoveryCertificateMissing =>
      'This device has no record of saving the certificate to a file. If you saved it during setup or on another device, check that the file and separate code are available. If you do not have the file, save the certificate under Devices.';

  @override
  String get settingsRecoveryBundleNoCopy =>
      'Your 24 words open this identity\'s key, but they do not reproduce it: half of that key exists only inside this device. Export a recovery certificate to have a copy that does.';

  @override
  String get settingsRecoveryPhraseOnly =>
      'This identity comes from your 24 words, and those words restore it exactly.';

  @override
  String get settingsRecoveryNothing =>
      'Nothing off this device restores this identity. Keep an archive with the identity in it, or export a recovery certificate.';

  @override
  String get settingsRecoveryUnavailable =>
      'Could not verify this identity’s recovery data. Do not delete this identity or rely on the recovery phrase alone. Check that your saved archive or recovery certificate and its secret are available.';

  @override
  String get settingsAnonymousRouting => 'Anonymous routing (onion)';

  @override
  String get settingsAnonymousEnabledHint =>
      'now routes over onion — applies on its next start';

  @override
  String get settingsAnonymousDisabledHint =>
      'no longer routes over onion — applies on its next start';

  @override
  String get settingsLazyMining => 'Background computation (PoW)';

  @override
  String get settingsLazyMiningEnabledHint =>
      'The node searches for a stronger proof of work. This uses CPU and drains the battery faster.';

  @override
  String get settingsLazyMiningDisabledHint =>
      'Uses more battery. Not needed for messages or calls.';

  @override
  String get settingsManageIdentities => 'Manage identities';

  @override
  String get manageTitle => 'Manage identities';

  @override
  String get manageActive => 'active';

  @override
  String get manageAnonOn => 'Route anonymously';

  @override
  String get manageAnonOff => 'Stop routing anonymously';

  @override
  String get manageBind => 'Bind existing identity';

  @override
  String get manageBindHint =>
      'Add an identity you already have to this master';

  @override
  String get manageBindBody =>
      'Enter the identity\'s own password to add it to this master. The identity is shared, not copied — it stays reachable by its own password too.';

  @override
  String get manageBindPassword => 'Identity password';

  @override
  String get manageBindLabel => 'Name in this master';

  @override
  String get manageBindError =>
      'Couldn\'t bind — wrong password, it\'s a master, or that name/identity is already here.';

  @override
  String get manageUnbind => 'Unbind from this master';

  @override
  String get manageUnbindBody =>
      'Removes this identity from this master only. Its space is NOT deleted — it still opens by its own password and from any other master that lists it.';

  @override
  String get manageUnbindLastError =>
      'Can\'t unbind the last identity. Delete it, or clear all data, instead.';

  @override
  String get manageDelete => 'Delete identity';

  @override
  String get manageDeleteBody =>
      'Permanently and irreversibly erases this identity — its keys, contacts, messages and files are scrubbed from the container. This cannot be undone.';

  @override
  String get manageDeleteLastError =>
      'Can\'t delete the last identity. Use \'Clear all data\' to remove everything.';

  @override
  String get settingsDecoyMaster => 'Set up decoy access';

  @override
  String get decoyTitle => 'Decoy (duress) access';

  @override
  String get decoySubtitle =>
      'A separate password that opens only the identities you select below.';

  @override
  String get decoyWarning =>
      'Anyone you give this password to sees the FULL content of every identity you tick. Include only genuinely safe ones.';

  @override
  String get decoyPassword => 'Duress password';

  @override
  String get decoyInclude => 'Identities to show under duress';

  @override
  String get decoyCreate => 'Create decoy access';

  @override
  String get decoyCreated => 'Decoy access created.';

  @override
  String get decoyPickOne => 'Select at least one identity.';

  @override
  String get decoyClash =>
      'Could not create the duress master. Try again or choose a different password.';

  @override
  String get languageSystem => 'System default';

  @override
  String get chatRequestTitle => 'This contact wants to connect';

  @override
  String get actionAccept => 'Accept';

  @override
  String get actionBlock => 'Block';

  @override
  String get actionOpen => 'Open';

  @override
  String get inviteAddContact => 'Add a contact';

  @override
  String get inviteShowToContact => 'Show this to your contact';

  @override
  String get inviteTooLarge => 'invite too large';

  @override
  String get inviteCopied => 'Invite copied';

  @override
  String get inviteIsSelf =>
      'That\'s your own invite — you can\'t add yourself.';

  @override
  String get inviteCopyMine => 'Copy my invite';

  @override
  String get identityDetails => 'Identity details';

  @override
  String get identityPublicKey => 'public key';

  @override
  String get identityAlgo => 'algorithm';

  @override
  String get invitePasteTheirs => 'Paste their invite';

  @override
  String get inviteScanTooltip => 'Scan QR with camera';

  @override
  String get scanTitle => 'Scan invite';

  @override
  String get scanHint => 'Point the camera at a contact\'s invite QR code';

  @override
  String get scanUnavailable => 'Camera unavailable — paste the invite instead';

  @override
  String get scanNotInvite => 'That QR is not an xVeil invite';

  @override
  String get scanTorchOn => 'Turn torch on';

  @override
  String get scanTorchOff => 'Turn torch off';

  @override
  String get inviteAddButton => 'Add contact';

  @override
  String get inviteInvalid => 'That is not a valid xVeil invite';

  @override
  String get networkRouteTitle => 'Route traffic (Proxy / VPN)';

  @override
  String get networkRouteSubActive => 'Routing active';

  @override
  String get networkRouteSubIdle => 'Route your traffic through veil';

  @override
  String get routeTitle => 'Route traffic';

  @override
  String get routeSocks5Title => 'Route my traffic (SOCKS5)';

  @override
  String get routeSocks5Hint =>
      'Bind a local SOCKS5 proxy and tunnel its traffic through veil to an exit node. Point a browser or system proxy at it to evade censorship and hide your location.';

  @override
  String get routeListenLabel => 'Local SOCKS5 address';

  @override
  String get routeListenHint =>
      'Loopback only (e.g. 127.0.0.1:1080) — keeps the proxy private to this device.';

  @override
  String get routeListenInvalid =>
      'Use a loopback host:port, e.g. 127.0.0.1:1080';

  @override
  String get routeExitNodeLabel => 'Exit node id (64-hex)';

  @override
  String get routeExitNodeHint =>
      'node_id of an exit you trust — e.g. one of your own nodes from “My nodes”.';

  @override
  String get routeExitNodeInvalid => 'Must be a 64-character hex node id';

  @override
  String get routeNeedExit => 'Set an exit node id to route through';

  @override
  String routeProxyAddress(String addr) {
    return 'Point your apps / browser at $addr';
  }

  @override
  String get routeServeTitle => 'Be an exit node';

  @override
  String get routeServeHint =>
      'Let other peers route their traffic out to the internet through this node. More exits make the network more censorship-resistant — but traffic will appear to originate from this device.';

  @override
  String get routeAllowPrivate => 'Allow private networks (advanced)';

  @override
  String get routeAllowPrivateHint =>
      'Let the exit reach loopback / RFC1918 / link-local addresses. Leave OFF on any public exit — it prevents reaching internal services and cloud metadata endpoints.';

  @override
  String get routeAppliesNextStart =>
      'Changes apply the next time the node starts.';

  @override
  String get vpnTitle => 'System VPN';

  @override
  String get vpnHint =>
      'Route device traffic through a veil exit. VPN starts its local SOCKS5 transport automatically; the separate SOCKS5 switch is only for direct proxy use.';

  @override
  String get vpnStatusRunning => 'Packet tunnel active';

  @override
  String get vpnStatusStarting => 'Starting packet tunnel…';

  @override
  String get vpnStatusStopping => 'Stopping packet tunnel…';

  @override
  String get vpnStatusStopped => 'Packet tunnel stopped';

  @override
  String get vpnStatusError => 'Packet tunnel error';

  @override
  String get vpnStatusUnsupported => 'Packet tunnel unavailable in this build';

  @override
  String get vpnUnsupportedDetail =>
      'This platform build has no native packet-tunnel engine yet. SOCKS5 remains available; xVeil will not claim that a VPN is active.';

  @override
  String get vpnRouteMode => 'Traffic selection';

  @override
  String get vpnRouteAll => 'All traffic';

  @override
  String get vpnRouteInclude => 'Only selected subnets';

  @override
  String get vpnRouteExclude => 'All except selected subnets';

  @override
  String get vpnApplicationRouting => 'Applications using VPN';

  @override
  String get vpnApplicationAll => 'All applications';

  @override
  String get vpnApplicationOnlySelected => 'Only selected applications';

  @override
  String get vpnApplicationOnlySelectedHint =>
      'Only the selected Android applications enter the tunnel; all other applications use the normal network.';

  @override
  String get vpnApplicationUnsupported =>
      'Per-application routing is available on Android. Consumer iOS/macOS VPNs do not expose the source application; Linux and Windows need a future process-routing backend.';

  @override
  String get vpnApplicationSelect => 'Select apps';

  @override
  String get vpnApplicationNoneSelected => 'Select at least one application';

  @override
  String vpnApplicationSelectedCount(Object count) {
    return '$count applications selected';
  }

  @override
  String get vpnApplicationPickerTitle => 'Applications using VPN';

  @override
  String get vpnApplicationPickerEmpty =>
      'No launchable applications are visible to Android.';

  @override
  String get vpnApplicationSearchEmpty => 'No applications match this search.';

  @override
  String vpnApplicationLoadError(Object error) {
    return 'Could not list applications: $error';
  }

  @override
  String get oproxyCatalogTitle => 'oproxy exits';

  @override
  String get oproxyAddTitle => 'Add oproxy';

  @override
  String get oproxyEditTitle => 'Edit oproxy';

  @override
  String oproxyShareTitle(Object name) {
    return 'Share $name';
  }

  @override
  String get oproxyShareAdmissionHint =>
      'The link says which node to route through. Whether they may is decided on the server: add their node id to the exit\'s allowlist, or the link will get them refused.';

  @override
  String get oproxyShareSend => 'Send to a contact';

  @override
  String oproxyShareSent(Object name) {
    return 'Sent to $name';
  }

  @override
  String get oproxyShareNoContacts => 'No contacts to send it to yet';

  @override
  String get oproxyShareNotAccepted =>
      'That contact has not accepted yet, so nothing was sent';

  @override
  String get oproxyShareSendRefused =>
      'The link was not sent or saved. Try again.';

  @override
  String get oproxyShareSendUnconfirmed =>
      'The link was saved in the chat, but network submission was not confirmed. Check the chat before resending.';

  @override
  String get oproxyName => 'Name';

  @override
  String get oproxyEmpty => 'Add at least one oproxy exit first.';

  @override
  String get oproxyNoDefault => 'No default oproxy is configured';

  @override
  String oproxyDefaultSummary(Object count) {
    return 'Default chain: $count exits';
  }

  @override
  String get oproxyDefaultOrderTitle => 'Default oproxy and fallbacks';

  @override
  String get oproxyDefaultOrderAction => 'Configure default and fallbacks';

  @override
  String get oproxyPrimary => 'Primary oproxy';

  @override
  String get oproxyUseDefault => 'Use default chain';

  @override
  String get oproxyVpnRouteTitle => 'Main VPN oproxy chain';

  @override
  String oproxyRouteSummary(Object fallbacks, Object primary) {
    return '$primary + $fallbacks fallbacks';
  }

  @override
  String oproxyRouteSummaryNoFailover(Object primary) {
    return '$primary — fallbacks off';
  }

  @override
  String get oproxyAutoFailover => 'Automatic oproxy failover';

  @override
  String get oproxyAutoFailoverHint =>
      'New connections try the next exit when the primary cannot open a route. Existing connections stay on their current exit.';

  @override
  String get oproxyApplicationRoutesTitle => 'Application oproxy routes';

  @override
  String get oproxyApplicationRoutesEmpty =>
      'No applications are selected for this VPN.';

  @override
  String oproxyApplicationRoutesCount(Object count) {
    return '$count application overrides';
  }

  @override
  String get vpnIncludedCidrs => 'Included subnets';

  @override
  String get vpnExcludedCidrs => 'Excluded subnets';

  @override
  String get vpnCidrsHint =>
      'One IPv4 or IPv6 CIDR per line, e.g. 10.20.0.0/16';

  @override
  String get vpnCidrsInvalid => 'Every route must be a valid IPv4 or IPv6 CIDR';

  @override
  String get vpnIncludedCountries => 'Countries routed through VPN (GeoIP)';

  @override
  String get vpnExcludedCountries => 'Countries bypassing VPN (GeoIP)';

  @override
  String get vpnCountriesHint =>
      'Two-letter country codes separated by spaces or commas, e.g. KZ, RU. Uses the bundled IPdeny snapshot; GeoIP is approximate.';

  @override
  String get vpnCountriesInvalid => 'Use two-letter country codes such as KZ';

  @override
  String get vpnRouteDns => 'Route DNS through VPN';

  @override
  String get vpnRouteDnsHint =>
      'Install the selected DNS servers on the tunnel interface to prevent resolver leaks.';

  @override
  String get vpnDnsServers => 'DNS servers';

  @override
  String get vpnDnsHint => 'One IPv4 or IPv6 address per line';

  @override
  String get vpnDnsInvalid => 'Every DNS server must be an IP address';

  @override
  String get vpnAllowLan => 'Allow local network';

  @override
  String get vpnAllowLanHint =>
      'Keep private and link-local subnets reachable outside the tunnel.';

  @override
  String get vpnMtu => 'Tunnel MTU';

  @override
  String get vpnMtuHint => '1280–9000; 1280 is safe across IPv4 and IPv6 paths';

  @override
  String get vpnMtuInvalid => 'MTU must be between 1280 and 9000';

  @override
  String get vpnNeedsListen =>
      'The local SOCKS5 address must be a loopback host:port, for example 127.0.0.1:1080. The VPN listens there itself.';

  @override
  String get vpnStartAlreadyRunning =>
      'A tunnel from a previous session is still shutting down. Try again in a moment.';

  @override
  String get vpnStartInvalidArgument =>
      'The packet engine rejected one of the settings — check the local SOCKS5 address, the DNS servers and the MTU.';

  @override
  String get vpnStartClosed =>
      'The packet engine is shut down. Restart the app and try again.';

  @override
  String get vpnStartRefused => 'The packet engine refused to start.';

  @override
  String get vpnStartWorkersStranded =>
      'Too many engine threads from earlier sessions are stuck, so starting another would make it worse. Restart the app.';

  @override
  String get vpnStartStoppedDuringStartup =>
      'The tunnel started and stopped again before it carried anything.';

  @override
  String get vpnStartSelectorMissing =>
      'Android did not provide what per-application routing needs. Route all traffic instead, or try again.';

  @override
  String get vpnStartEngineMissing =>
      'This build has no packet engine, so the system VPN cannot run.';

  @override
  String get vpnNeedsProxy =>
      'Select a valid exit node first. VPN starts its SOCKS5 transport automatically.';

  @override
  String get vpnStart => 'Start VPN';

  @override
  String get vpnStop => 'Stop VPN';

  @override
  String get networkNodesTitle => 'My nodes';

  @override
  String get networkNodesSub => 'Add a node over SSH, run ogate/oproxy';

  @override
  String networkNodesSubCount(int count) {
    return '$count nodes';
  }

  @override
  String get nodesTitle => 'My nodes';

  @override
  String get nodesEmpty => 'No nodes yet';

  @override
  String get nodesEmptyHint =>
      'Add a server you run as an exit / relay — then route your traffic through it from “Route traffic”.';

  @override
  String get nodesAdd => 'Add node';

  @override
  String get nodesAddChoiceTitle => 'What kind of node are you adding?';

  @override
  String get nodesAddExisting => 'Add an existing node';

  @override
  String get nodesAddExistingHint =>
      'Register a node that is already installed and has a node id.';

  @override
  String get nodesAddExistingFieldsHint =>
      'Required: label and node ID. SSH fields are optional and only needed to manage the server. A password or key can be saved below in xVeil\'s encrypted storage.';

  @override
  String get nodesBootstrapNew => 'Bootstrap a new node over SSH';

  @override
  String get nodesBootstrapNewHint =>
      'Install veil on a Linux server; its node id will be saved automatically.';

  @override
  String get nodesBootstrapFieldsHint =>
      'Required: label, SSH host, and SSH user. The port defaults to 22. A password or key can be saved below; the node ID is saved after provisioning.';

  @override
  String get nodesBootstrapContinue => 'Continue to provisioning';

  @override
  String get nodeEdit => 'Edit node';

  @override
  String get nodeLabelLabel => 'Label *';

  @override
  String get nodeLabelRequired => 'Enter a label';

  @override
  String get nodeIdLabel => 'Node ID (64 hex, optional)';

  @override
  String get nodeIdRequiredLabel => 'Node ID (64 hex) *';

  @override
  String get nodeIdHintText =>
      'The node\'s veil id — lets you route your traffic through it.';

  @override
  String get nodeIdInvalid => 'Must be a 64-character hex node id';

  @override
  String get nodeIdRequired =>
      'Enter the existing node\'s 64-character node id';

  @override
  String get nodeSshHostLabel => 'SSH host (optional)';

  @override
  String get nodeSshHostRequiredLabel => 'SSH host *';

  @override
  String get nodeSshHostRequired => 'Enter the SSH host for the new server';

  @override
  String get nodeSshPortLabel => 'SSH port (defaults to 22)';

  @override
  String get nodeSshUserLabel => 'SSH user (optional)';

  @override
  String get nodeSshUserRequiredLabel => 'SSH user *';

  @override
  String get nodeSshUserRequired => 'Enter the SSH user for the new server';

  @override
  String get actionSave => 'Save';

  @override
  String get nodeRemove => 'Remove node';

  @override
  String get nodeRemoveConfirm =>
      'Remove this node from your list? The remote server is not touched.';

  @override
  String get nodeUseAsExit => 'Use as routing exit';

  @override
  String get nodeUseAsExitDone => 'Set as your SOCKS5 routing exit';

  @override
  String get nodeNeedsNodeId => 'Add the node id to route through this node';

  @override
  String get nodeProvision => 'Provision veil node over SSH';

  @override
  String get nodeManage => 'Manage node';

  @override
  String get nodeInventory => 'Inspect installation and status';

  @override
  String get nodeShareEntry => 'Share a way into the network';

  @override
  String get nodeShareEntryHint =>
      'Asks the node how it can be reached, then hands that over. The link adds this node as an ENTRY POINT: no contact, no chat, and nothing about who shared it.';

  @override
  String nodeShareEntryTitle(Object name) {
    return 'Entry point: $name';
  }

  @override
  String get nodeShareEntryNone =>
      'This node did not give an address anybody could dial';

  @override
  String get fleetUpdateTitle => 'Node updates';

  @override
  String get fleetUpdateCheck => 'Check the nodes';

  @override
  String fleetUpdateApply(Object count) {
    return 'Update $count node(s)';
  }

  @override
  String get fleetUpdateCurrent => 'Up to date';

  @override
  String get fleetUpdateUnreachable => 'Did not answer';

  @override
  String get fleetUpdateNothing => 'Nothing to update';

  @override
  String get fleetUpdateNotChecked =>
      'Ask the nodes what they are running, then decide';

  @override
  String get fleetUpdateUnreachableNote =>
      'These were not reached, so they are not part of the update:';

  @override
  String get nodeAutoUpdate => 'Keep this node updated';

  @override
  String get nodeAutoUpdateHint =>
      'The server checks daily for a new veil release and installs it as root, unattended. Updating deliberately is recommended: this trusts whoever can publish a release, because the digest it verifies is published alongside the binary. It keeps the previous binary and restores it if the node does not come back.';

  @override
  String get nodeExitRefusesThisDevice =>
      'This exit admits nobody yet: add this device\'s node id to proxy.exit.allowed_node_ids on the server, or it will refuse every stream once the node is updated.';

  @override
  String get nodeInstallUpdate => 'Install or update software';

  @override
  String get nodeServices => 'Services';

  @override
  String get nodeAdvancedConfig => 'Advanced configuration';

  @override
  String get nodeServiceStatus => 'Status';

  @override
  String get nodeServiceStart => 'Start';

  @override
  String get nodeServiceStop => 'Stop';

  @override
  String get nodeServiceRestart => 'Restart';

  @override
  String get nodeServiceEnable => 'Enable and start';

  @override
  String get nodeServiceDisable => 'Stop and disable';

  @override
  String get nodeConfigLoad => 'Load from server';

  @override
  String get nodeConfigApply => 'Validate, apply and restart';

  @override
  String get exitAdmissionTitle => 'Who may exit through this node';

  @override
  String get exitAdmissionNobody =>
      'Nobody. The exit is on and the list is empty, so it refuses every stream.';

  @override
  String get exitAdmissionOpen => 'Open exit — any node may use it';

  @override
  String get exitAdmissionAddHint => 'node id (64 hex)';

  @override
  String get exitAdmissionAdd => 'Admit';

  @override
  String get exitAdmissionInvalid => 'A node id is 64 hexadecimal characters';

  @override
  String get exitAdmissionUnsaved =>
      'Edited here. Press Apply to send it to the server.';

  @override
  String get exitAdmissionUnreadable =>
      'The config could not be read here: the exit list is spread over several lines, or the table appears twice. Edit it in the text below.';

  @override
  String get nodeConfigNotLoaded =>
      'Load the current server config before editing it.';

  @override
  String get nodeUninstallSoftware => 'Uninstall software (keep data)';

  @override
  String get nodeDebootstrap => 'Debootstrap node (erase everything)';

  @override
  String get nodeDebootstrapConfirm =>
      'This permanently deletes the remote node identity, state, configs and all veil/ogate/oproxy software. Type DELETE to continue.';

  @override
  String get nodeDebootstrapType => 'Type DELETE';

  @override
  String get nodeOperationOutput => 'Server output';

  @override
  String get nodeOperationRun => 'Run command';

  @override
  String get nodeSelectServices => 'Select services';

  @override
  String get provisionTitle => 'Provision over SSH';

  @override
  String get provisionReleaseSection => 'veil-cli release';

  @override
  String get provisionReleaseTarget => 'Server architecture';

  @override
  String get provisionReleaseTargetX64 => 'x86_64 Linux (portable musl)';

  @override
  String get provisionReleaseTargetArm64 => 'ARM64 Linux (portable musl)';

  @override
  String get provisionReleaseRefresh => 'Refresh GitHub fields';

  @override
  String get provisionSourceGithub => 'GitHub release';

  @override
  String get provisionSourceCustom => 'Custom link';

  @override
  String get provisionReleaseLoading =>
      'Loading the latest release from GitHub…';

  @override
  String provisionReleaseLoaded(String tag) {
    return 'Loaded GitHub release $tag';
  }

  @override
  String provisionReleaseError(String error) {
    return 'Could not auto-fill from GitHub: $error. You can enter both values manually.';
  }

  @override
  String get provisionReleaseUrl => 'veil-cli release URL';

  @override
  String get provisionReleaseHint =>
      'Filled automatically from the official veilnetwork/veil GitHub release. Choose Custom link to override it.';

  @override
  String get provisionCustomReleaseHint =>
      'Enter a direct HTTPS link to your binary. You must also supply its SHA-256 below.';

  @override
  String get provisionSha256 => 'veil-cli SHA-256';

  @override
  String get provisionSha256Hint =>
      'Required. The 64-hex SHA-256 published with that binary. Installation aborts on the server if the download does not match — this is what stops a tampered binary from running as root.';

  @override
  String get provisionRunExit => 'Run as an exit (route my traffic through it)';

  @override
  String get provisionComponents => 'Components';

  @override
  String get provisionTransports => 'Incoming transports';

  @override
  String get provisionTransportObfs4TcpHint =>
      'Obfuscated TCP listener for censorship-resistant peer connections.';

  @override
  String get provisionTransportTcpHint =>
      'Plain TCP listener without transport encryption.';

  @override
  String get provisionTransportTlsHint =>
      'TCP listener protected by the shared TLS certificate below.';

  @override
  String get provisionTransportQuicHint =>
      'QUIC listener over UDP, protected by the shared TLS certificate below.';

  @override
  String get provisionTransportWsHint =>
      'Plain WebSocket. No certificate, so it survives an HTTP proxy but not an observer — put it behind a TLS front, or prefer wss.';

  @override
  String get provisionTransportWssHint =>
      'Secure WebSocket listener, protected by the shared TLS certificate below.';

  @override
  String provisionTransportPort(String transport) {
    return '$transport port';
  }

  @override
  String provisionTransportNetwork(String protocol) {
    return 'Network protocol: $protocol';
  }

  @override
  String get provisionTransportCommon => 'Shared transport settings';

  @override
  String get provisionTransportCommonHint =>
      'These values apply to every selected incoming transport.';

  @override
  String get provisionAdvertiseHost => 'Public host / IP (optional)';

  @override
  String get provisionAdvertiseHostHint =>
      'The same public address is advertised for every selected transport; each one keeps its own port.';

  @override
  String get provisionTlsShared => 'TLS certificate';

  @override
  String provisionTlsSharedHint(String transports) {
    return 'Used by: $transports. Choose how the certificate is supplied to every selected TLS transport.';
  }

  @override
  String get provisionTlsMode => 'Certificate source';

  @override
  String get provisionTlsModeExisting => 'Existing files';

  @override
  String get provisionTlsModeAutomatic => 'Automatic';

  @override
  String get provisionTlsModeSelfSigned => 'Self-signed';

  @override
  String get provisionTlsAutomaticName => 'Domain or IP (optional override)';

  @override
  String get provisionTlsAutomaticNameHint =>
      'Leave empty to use the public host / IP above. A DNS name gets Let\'s Encrypt; an IP gets a self-signed certificate with an IP SAN.';

  @override
  String get provisionTlsLetsEncryptHint =>
      'Let\'s Encrypt will be requested on the server. The domain must point to this server and inbound TCP port 80 must be open. Renewal is configured automatically.';

  @override
  String get provisionTlsIpHint =>
      'An IP address cannot use the standard Let\'s Encrypt flow here. A self-signed certificate with this IP in its SAN will be generated on the server.';

  @override
  String get provisionTlsUnknownHint =>
      'Enter a domain or IP here, or set the public host / IP above.';

  @override
  String get provisionTlsEmail => 'Let\'s Encrypt account email';

  @override
  String get provisionTlsAgreeTerms =>
      'I agree to the Let\'s Encrypt terms of service';

  @override
  String get provisionTlsSelfSignedName => 'Domain or IP in the certificate';

  @override
  String get provisionTlsSelfSignedNameHint =>
      'The value is written into the certificate\'s DNS or IP subject alternative name.';

  @override
  String get provisionTlsSelfSignedDays => 'Validity in days (1–3650)';

  @override
  String get provisionTlsSelfSignedHint =>
      'Clients must trust this self-signed certificate explicitly. Its private key is generated and kept on the server.';

  @override
  String get provisionTlsCert => 'Remote TLS certificate path';

  @override
  String get provisionTlsKey => 'Remote TLS private-key path';

  @override
  String get provisionTlsCa => 'Remote TLS CA path (optional)';

  @override
  String provisionComponentUrl(String component) {
    return '$component release URL';
  }

  @override
  String provisionComponentSha(String component) {
    return '$component SHA-256';
  }

  @override
  String get provisionScriptLabel =>
      'Runs on the server as root — review before running:';

  @override
  String get provisionPskMissing =>
      'Deployment PSK isn\'t bundled in this build, so the node can\'t join the network. Provisioning is unavailable.';

  @override
  String get provisionRun => 'Run over SSH';

  @override
  String get provisionRunning =>
      'Provisioning… (mining the identity can take a while)';

  @override
  String get provisionNeedUrl => 'Enter an https release URL';

  @override
  String get provisionInvalidConfig =>
      'Check the required release, transport, port, and TLS fields';

  @override
  String get provisionAddedPeer => 'Added the server to the peer list';

  @override
  String provisionPeerFailed(String reason) {
    return 'Could not add the server as a peer: $reason';
  }

  @override
  String get provisionAddedProxy => 'Added the oproxy exit to the proxy list';

  @override
  String get provisionProxyNeedsNodeId =>
      'oproxy installed, but the server reported no node id — cannot add it to the proxy list';

  @override
  String get provisionSavedNodeId => 'Saved the node id reported by the server';

  @override
  String get nodeSshConnect => 'Connect over SSH';

  @override
  String sshDialogTitle(String host) {
    return 'SSH to $host';
  }

  @override
  String get sshUsePassword => 'Password';

  @override
  String get sshUseKey => 'Private key';

  @override
  String get sshPasswordLabel => 'Password';

  @override
  String get sshRemoteConfigEmpty => 'The server returned no readable config.';

  @override
  String get sshKeyLabel => 'Private key (PEM)';

  @override
  String get sshKeyPassphraseLabel => 'Key passphrase (optional)';

  @override
  String get sshCredsNotSaved =>
      'Credentials entered here are used once. Manage saved credentials in the node card.';

  @override
  String get sshCredentialsTitle => 'SSH authentication';

  @override
  String get sshSavedPasswordLabel => 'Saved SSH password (optional)';

  @override
  String get sshSavedPasswordHint =>
      'Leave empty to remove the saved password.';

  @override
  String get sshCredentialsEncryptedHint =>
      'The password and private key are stored only inside xVeil\'s encrypted container.';

  @override
  String get sshCredentialsEndpointCleared =>
      'The SSH endpoint changed, so the saved password and key were cleared for safety.';

  @override
  String get sshGenerateEd25519 => 'Generate an Ed25519 key';

  @override
  String get sshRegenerateEd25519 => 'Generate a new Ed25519 key';

  @override
  String get sshSavedEd25519Title => 'Saved Ed25519 key';

  @override
  String get sshPublicKeyLabel =>
      'Add this line to ~/.ssh/authorized_keys on the server:';

  @override
  String get sshCopyPublicKey => 'Copy public key';

  @override
  String get sshPublicKeyCopied => 'Public key copied';

  @override
  String get sshRemoveSavedKey => 'Remove saved key';

  @override
  String get sshUseSavedKeyHint => 'Leave empty to use the saved Ed25519 key.';

  @override
  String get sshOtherKeyLabel => 'Another private key (PEM, this time only)';

  @override
  String get sshCredentialRequired => 'Enter a password or private key';

  @override
  String get sshCredentialsSaving => 'Saving…';

  @override
  String sshCredentialsSaveFailed(String error) {
    return 'Could not save SSH credentials: $error';
  }

  @override
  String nodeRegistrySaveFailed(String error) {
    return 'The node list could not be saved: $error';
  }

  @override
  String nodeHostKeyNotRemembered(String error) {
    return 'The host key could not be saved: $error. The next connection will ask you to confirm it again.';
  }

  @override
  String nodeRemoteChangedLocalNot(String error) {
    return 'The server was changed, but this app could not record it: $error';
  }

  @override
  String sshKeyGenerationFailed(String error) {
    return 'Could not generate the key: $error';
  }

  @override
  String get sshConnectRun => 'Connect & check';

  @override
  String get sshConnecting => 'Connecting…';

  @override
  String sshDone(String code) {
    return 'Done (exit $code)';
  }

  @override
  String sshError(String err) {
    return 'Failed: $err';
  }

  @override
  String get nodeCheckReachable => 'Check reachability';

  @override
  String get nodeChecking => 'Checking…';

  @override
  String get nodeReachable => 'Reachable';

  @override
  String get nodeUnreachable => 'Unreachable';

  @override
  String get networkExtTitle => 'Extensions (Lua)';

  @override
  String get networkExtSub => 'Load sandboxed add-ons';

  @override
  String get networkComingLater => 'Coming in a later milestone';

  @override
  String get networkFileLimit =>
      'The node could not start. xVeil reached its limit for open files and connections. Quit the app completely and reopen it.';

  @override
  String get networkStatusError => 'Error';

  @override
  String get networkBackgroundTitle => 'Keep running in background';

  @override
  String get networkBackgroundHint =>
      'Android only. Keep the node, proxy, and message delivery running when the window is closed. Your session stays in memory and xVeil checks sign-in when you reopen it. Android shows a persistent notification and battery use may increase.';

  @override
  String get networkBackgroundAllowTitle => 'Allow background work';

  @override
  String get networkBackgroundAllowBody =>
      'For messages to arrive while xVeil is in the background, allow it to run without battery restrictions. On some phones (e.g. Xiaomi, Samsung) you must ALSO enable “Autostart” / remove battery limits in the app\'s settings.';

  @override
  String get networkBackgroundAllowGrant => 'Allow';

  @override
  String get networkBackgroundOpenSettings => 'App settings';

  @override
  String get callBatteryAllowTitle => 'Keep calls alive in the background?';

  @override
  String get callBatteryAllowBody =>
      'Some phones stop a call when you switch away from xVeil. Allow it to ignore battery optimization so backgrounded calls keep running.';

  @override
  String get networkBackgroundLater => 'Later';

  @override
  String get peersTitle => 'Connected peers';

  @override
  String get peersSectionActive => 'Active';

  @override
  String get peersSectionInactive => 'Inactive';

  @override
  String get peersEmpty => 'No peers yet';

  @override
  String get peersEmptyHint =>
      'When your node connects to others, they appear here.';

  @override
  String get peerActiveNow => 'active now';

  @override
  String get peerNeverSeen => 'not yet connected';

  @override
  String get peerLastSeenLabel => 'last active';

  @override
  String get peerDetailsTitle => 'Peer details';

  @override
  String get peerFieldNodeId => 'node_id';

  @override
  String get peerFieldTransport => 'transport';

  @override
  String get peerFieldState => 'state';

  @override
  String get peerFieldDirection => 'direction';

  @override
  String get peerFieldLastSeen => 'last active (seen by this device)';

  @override
  String get peerStateActive => 'Active';

  @override
  String get peerStateConnecting => 'Connecting';

  @override
  String get peerStateClosed => 'Disconnected';

  @override
  String get peerStateUnknown => 'Unknown';

  @override
  String get peerDirInbound => 'Inbound';

  @override
  String get peerDirOutbound => 'Outbound';

  @override
  String get peerDirUnknown => 'Unknown';

  @override
  String get timeJustNow => 'just now';

  @override
  String timeMinutesAgo(int n) {
    return '${n}m ago';
  }

  @override
  String timeHoursAgo(int n) {
    return '${n}h ago';
  }

  @override
  String timeDaysAgo(int n) {
    return '${n}d ago';
  }

  @override
  String get peersAddAction => 'Add peer';

  @override
  String get peersAddTitle => 'Add a peer by link';

  @override
  String get peersAddHint =>
      'Paste a veil:bootstrap link. A node produces its own with `veil-cli bootstrap invite`; a deployed server saves it here automatically.';

  @override
  String get peersAddFieldLabel => 'Bootstrap link';

  @override
  String get peersAddPaste => 'Paste';

  @override
  String peersAddInvalid(String reason) {
    return 'Not a bootstrap link: $reason';
  }

  @override
  String get peersAddNoTransport =>
      'This link carries an identity but no address, so there is nothing to dial. Use it to add a contact instead.';

  @override
  String get peersAddNoNode => 'The node is not running yet';

  @override
  String get peersAddDone => 'Peer added';

  @override
  String peersAddFailed(String reason) {
    return 'Could not add the peer: $reason';
  }

  @override
  String peersAddResolved(String nodeId, String transport) {
    return 'node $nodeId… via $transport';
  }

  @override
  String get peersShareAction => 'Share entry nodes';

  @override
  String get peersShareTitle => 'Share entry nodes';

  @override
  String get peersShareSubtitle =>
      'Pick nodes to give a friend working entry points to the network — useful if the default seeds are blocked where they are. This shares ONLY these nodes, never your identity.';

  @override
  String get peersShareNone => 'No known entry nodes to share';

  @override
  String get peersShareSelectOne => 'Select at least one node';

  @override
  String get peersShareGenerate => 'Generate link';

  @override
  String get peersShareScanHint =>
      'Have your friend scan this or open the link in xVeil';

  @override
  String get peerActiveBadge => 'active';

  @override
  String peersImported(int n) {
    return 'Added $n entry nodes';
  }

  @override
  String get onboardRepeatPassword => 'Repeat password';

  @override
  String get onboardPasswordTitle => 'Set a password';

  @override
  String get onboardPasswordSubtitle =>
      'This password unlocks your space on this device. There is no reset.';

  @override
  String get onboardPasswordTooShort => 'Use at least 6 characters';

  @override
  String get onboardPasswordMismatch => 'Passwords do not match';

  @override
  String get securityCenterTooltip => 'Security';

  @override
  String get securityCenterAnonymousOn => 'This identity routes over onion';

  @override
  String get securityCenterAnonymousOff =>
      'This identity does not route over onion';

  @override
  String get securityCenterTitle => 'Security & network';

  @override
  String get callStartTooltip => 'Call';

  @override
  String get callAudio => 'Audio call';

  @override
  String get callVideo => 'Video call';

  @override
  String get callScreen => 'Screen share';

  @override
  String get callIncoming => 'Incoming call';

  @override
  String get callDialing => 'Calling…';

  @override
  String get callConnecting => 'Connecting…';

  @override
  String get callActive => 'In call';

  @override
  String get callAccept => 'Accept';

  @override
  String get callDecline => 'Decline';

  @override
  String get callEnd => 'End call';

  @override
  String get callCancel => 'Cancel';

  @override
  String get callEnded => 'Call ended';

  @override
  String get callMicOn => 'Mic on';

  @override
  String get callMicOff => 'Mic off';

  @override
  String get callPeerMicOff => 'Muted their microphone';

  @override
  String get callCameraOn => 'Camera on';

  @override
  String get callCameraOff => 'Camera off';

  @override
  String get callDevices => 'Devices';

  @override
  String get callSettingsAudio => 'Audio';

  @override
  String get callSettingsVideo => 'Video';

  @override
  String get callAudioOutput => 'Audio output';

  @override
  String get callSpeaker => 'Speaker';

  @override
  String get callEarpiece => 'Phone earpiece';

  @override
  String get callCameras => 'Cameras';

  @override
  String get callSpeakers => 'Output devices';

  @override
  String get callSystemAudioInput => 'System microphone';

  @override
  String get callSystemAudioOutput => 'System output';

  @override
  String get callMicrophones => 'Microphones';

  @override
  String get callDisplays => 'Displays';

  @override
  String get callWindows => 'Windows';

  @override
  String get callNoAudioDevices => 'No audio devices available';

  @override
  String get callNoCaptureDevices => 'No capture devices available';

  @override
  String get callDeviceSwitchFailed => 'Could not switch device';

  @override
  String get callConnectionFailed => 'Could not connect the call.';

  @override
  String get callSwitchCamera => 'Switch camera';

  @override
  String get callScreenOn => 'Sharing screen';

  @override
  String get callScreenOff => 'Share screen';

  @override
  String get callScreenWaiting => 'Waiting for shared screen…';

  @override
  String get callScreenPermissionRequired =>
      'Allow Screen Recording for xveil in System Settings, then try again';

  @override
  String get callOpenScreenSettings => 'Open Settings';

  @override
  String get groupCallOngoing => 'Group call in progress';

  @override
  String get groupCallJoinAction => 'Join';

  @override
  String get callVideoPaused => 'Video paused';

  @override
  String get callVideoWaiting => 'Waiting for video…';

  @override
  String get callPathOnion => 'Anonymous (onion)';

  @override
  String get callPathRelay => 'Relayed';

  @override
  String get callPathP2P => 'Direct (P2P)';

  @override
  String get callPathNoDirectSession => 'no direct link';

  @override
  String get groupCallTitle => 'Group call';

  @override
  String get groupCallIncoming => 'Incoming group call';

  @override
  String get groupCallPlatformUnavailable =>
      'Group calls and voice channels are unavailable on this platform.';

  @override
  String get groupCallStartAudio => 'Start group audio call';

  @override
  String get groupCallConnectionFailed =>
      'Could not connect to the group call.';

  @override
  String get groupCallStartVideo => 'Start group video call';

  @override
  String get callRequireP2P => 'Allow P2P for this contact in chat settings.';

  @override
  String get callLocalBusy => 'Another call is already active';

  @override
  String get callMediaStopping =>
      'xVeil is still releasing the microphone and camera from the previous call. Try again in a few seconds.';

  @override
  String get groupCallLeave => 'Leave call';

  @override
  String get groupCallEndEveryone => 'End for everyone';

  @override
  String get groupCallMinimize => 'Minimize group call';

  @override
  String get groupCallExpand => 'Open group call';

  @override
  String get settingsNickname => 'Nickname';

  @override
  String get settingsNicknameHint => 'Claim an @name others can find you by';

  @override
  String get videoPlayError => 'Could not play this video';

  @override
  String get videoPlayUnsupported =>
      'The built-in decoder cannot play this format. On Linux, system GStreamer codecs can enable additional formats.';

  @override
  String get emojiSearchHint => 'Search emoji';

  @override
  String get chatEmojiTooltip => 'Emoji';

  @override
  String get chatMoreActions => 'More actions';

  @override
  String get composerCamera => 'Camera';

  @override
  String get composerUploadPhoto => 'Upload photo';

  @override
  String get composerUploadVideo => 'Upload video';

  @override
  String get composerUploadFile => 'Upload file';

  @override
  String get composerPoll => 'Poll';

  @override
  String get composerLocation => 'Location';

  @override
  String get composerPlanned => 'Planned';

  @override
  String get composerGif => 'GIF';

  @override
  String get composerGifLocal => 'Choose GIF from device';

  @override
  String get composerGifPrivacy =>
      'No external GIF search: your query never leaves xVeil.';

  @override
  String get composerCameraUnavailable =>
      'Camera capture is unavailable on this device';

  @override
  String get nicknameTitle => 'Nickname';

  @override
  String get nicknameIntro =>
      'A nickname is a public @name on the veil network that resolves to this identity. Claiming costs proof-of-work: short names cost much more. A name can be taken over by strictly more work, so you can reinforce yours anytime.';

  @override
  String get nicknameFieldLabel => 'Name (a–z, 0–9, _)';

  @override
  String get nicknameCheck => 'Check availability';

  @override
  String get nicknameFree => 'Available';

  @override
  String get nicknameMineVerdict => 'Already yours';

  @override
  String nicknameTakenWeight(String weight) {
    return 'Taken — protection weight $weight';
  }

  @override
  String get nicknameClaim => 'Claim name';

  @override
  String get nicknameNoIdentityKeyHere =>
      'This device has no copy of the identity key, so it cannot claim a name for it. Claim from the device that holds the identity, or bring its recovery certificate here first.';

  @override
  String get nicknameMiningLabel => 'Mining proof-of-work…';

  @override
  String nicknameMiningStats(String weight, String target, String hashes) {
    return 'weight $weight / $target · $hashes hashes';
  }

  @override
  String get nicknamePublishing => 'Publishing…';

  @override
  String get nicknameWeightExplain =>
      'Protection weight is the cumulative proof-of-work pinned to the name — the value shown is the live network weight. Taking the name over requires strictly more work; Reinforce raises that price.';

  @override
  String nicknameOwnedTakenOver(String weight) {
    return 'The name was taken over with heavier work (rival weight $weight). Reinforce wins it back by mining strictly more.';
  }

  @override
  String nicknameOwnedWeight(String weight) {
    return 'Protection weight $weight';
  }

  @override
  String get nicknameTopUp => 'Reinforce (mine more)';

  @override
  String get nicknameClaimed => 'Name published';

  @override
  String get nicknameNotFound => 'Name not found on the network';

  @override
  String get nicknameIsSelf => 'That name points to you';

  @override
  String get nicknameOwnerChanged =>
      'This name has changed owners on the network. The contact still points to the person you added.';

  @override
  String get settingsDevices => 'My devices';

  @override
  String get settingsDevicesHint =>
      'Link, review, or revoke devices that share this identity';

  @override
  String get devicesThisDevice => 'This device';

  @override
  String get devicesNoGroup => 'No other devices are linked yet';

  @override
  String get devicesLinkNew => 'Link a new device';

  @override
  String get devicesJoinExisting => 'Join an existing device';

  @override
  String get devicesPairQrHint =>
      'Select Scan on the new device.\nScan this QR code or paste the pairing code.';

  @override
  String get devicesPairLanUnavailable =>
      'Code unavailable. Reopen this screen or select Scan.';

  @override
  String get devicesPairCannotReach =>
      'Device unreachable. Check Veil or local network connectivity and scan the QR code again.';

  @override
  String get devicesPairQrExpires =>
      'This code expires in 10 minutes. Reopen this screen if it expires.';

  @override
  String devicesPairRequest(String device, String code) {
    return 'Phone $device requests access. Comparison code: $code';
  }

  @override
  String get devicesPairCompare =>
      'Compare the codes on both devices. If they match, approve the link.';

  @override
  String get devicesPairCodesMatch => 'The codes on both devices match';

  @override
  String get devicesPairTabShow => 'Show QR';

  @override
  String get devicesPairTabScan => 'Scan';

  @override
  String get devicesPairReplyHint =>
      'After approval, scan the QR code returned by the other device or paste its code below.';

  @override
  String get devicesPairReplyScan => 'Scan reply QR code';

  @override
  String get devicesPairSending =>
      'Approval complete. Waiting for the phone to receive setup, then encrypted history will be sent.';

  @override
  String get devicesPairManualFallback => 'If the phone did not receive setup';

  @override
  String get devicesPairScanHint =>
      'On your other device open\nMy devices → Link new device.\nScan the QR code or paste the pairing code.';

  @override
  String get devicesPairScan => 'Scan device QR code';

  @override
  String devicesPairWait(String code) {
    return 'Comparison code: $code. Compare it on both devices and approve on the other device.';
  }

  @override
  String get devicesPhrase => 'Recovery phrase';

  @override
  String get devicesPhraseHint =>
      'The phrase decrypts the sovereign key for this one action. It is not stored.';

  @override
  String get devicesRecoveryCode => 'Recovery code';

  @override
  String get devicesRecoveryCodeHint =>
      'The code decrypts the recovery certificate for this one action. It is not stored.';

  @override
  String get devicesTargetInvite => 'New device invitation';

  @override
  String get devicesTargetInviteHint =>
      'Select Show QR on the new device.\nScan its QR code or paste its invitation.';

  @override
  String get devicesShowMyInvite =>
      'On your other device open\nMy devices → Link new device.\nChoose Scan and scan this QR code or paste the copied invitation.';

  @override
  String get devicesPrepare => 'Prepare secure link';

  @override
  String get devicesHistoryHeavyMedia =>
      'Also download heavy media from the history';

  @override
  String get devicesHistoryHeavyMediaHint =>
      'Files above your auto-download size come with the history for the next 24 hours. Off: they stay as links and download when you open them.';

  @override
  String get devicesAdoptionQrTitle => 'Scan this on the new device';

  @override
  String get devicesAdoptionQrHint =>
      'Keep this screen open. On the new device, scan or paste this code. Once the new device is ready, send the encrypted setup from here.';

  @override
  String get browserLinkQr => 'Show QR sequence for the browser';

  @override
  String get browserLinkQrHint =>
      'In the browser, scan the reply. Keep the camera pointed at this screen until it reads all parts.';

  @override
  String get devicesQrTooLarge =>
      'This code is too long to be shown as a QR code. Copy it and paste it on the other device, or send the encrypted setup over the network instead.';

  @override
  String get devicesSendSetup => 'New device is ready — send setup';

  @override
  String get devicesSetupSent => 'Encrypted setup sent';

  @override
  String get devicesJoinToken => 'Pairing code';

  @override
  String get devicesWaitTitle => 'Ready to receive';

  @override
  String get devicesWaitHint =>
      'On the existing device, press “send setup”. This screen will finish automatically.';

  @override
  String get devicesJoined => 'Device linked';

  @override
  String get devicesInvalidToken => 'Invalid or mismatched device setup code';

  @override
  String get devicesExpiredToken => 'This setup code has expired';

  @override
  String get devicesRevoke => 'Revoke device';

  @override
  String get devicesSecretDidNotFit =>
      'That secret did not open this identity. Check for a missing or extra word, and for a typo — spacing and capitals do not matter.';

  @override
  String devicesPhraseWordCount(int count, int total) {
    return '$count of $total words';
  }

  @override
  String get onboardCertFreshTitle => 'Save access to your identity';

  @override
  String get onboardCodeRandom => 'Random';

  @override
  String get onboardCodeCustom => 'Custom';

  @override
  String get onboardCodeNone => 'No code';

  @override
  String get onboardCodeRepeat => 'Repeat recovery code';

  @override
  String get onboardCodeMismatch => 'Codes do not match';

  @override
  String get onboardCodeRules =>
      'At least 12 characters, up to 256 bytes. This code cannot be reset.';

  @override
  String get onboardCodeSaved =>
      'Your recovery code protects this certificate.';

  @override
  String get onboardUseFile => 'Use certificate without a code';

  @override
  String get onboardLocalPassword =>
      'This password unlocks the app on this device.\nIt does not replace the recovery code.';

  @override
  String get onboardCertFreshWhy =>
      'Save your certificate. If you use a recovery code, keep it separate from the file.';

  @override
  String get onboardCertFreshFailed =>
      'The identity could not be made on this device, so none was. Nothing has been created and nothing was written. Go back and try again; if it keeps failing, this build cannot reach the component that makes keys.';

  @override
  String get onboardCertFreshMustSave =>
      'Save the certificate to a file first. It exists only on this screen, and nothing else can restore this identity.';

  @override
  String get onboardCertTitle => 'A way back if every device is lost';

  @override
  String get onboardCertWhy =>
      'This identity is named by a key in two halves. Your 24 words fix one of them; the other is drawn at random and exists only in the recovery certificate. The words alone will NOT bring this address back — restoring without the certificate gives a different identity, and nobody who knows you can reach the new one. Make the certificate now.';

  @override
  String get onboardCertRolePhrase =>
      'The 24 words are half of the key, and the password to the certificate. On their own they restore a DIFFERENT identity — not this one.';

  @override
  String get onboardCertRoleFile =>
      'The certificate is the only complete copy of the key. Only it brings back the address your contacts hold.';

  @override
  String get onboardCertRoleCode =>
      'The code unlocks the certificate. Store it APART from the file — together they are the whole identity.';

  @override
  String get onboardCertCreate => 'Create the certificate';

  @override
  String get onboardCertSkip => 'Not now';

  @override
  String get onboardCertContinue => 'Done — continue';

  @override
  String get onboardCertLater =>
      'You can do this later in Settings → Devices → “Create recovery certificate”. It will ask for the 24 words you just saved. Until a certificate exists, losing every device loses this identity — the words cannot bring it back on their own.';

  @override
  String get onboardCertFailed =>
      'The certificate could not be created. You can make one later from Settings → Devices.';

  @override
  String get onboardCertNotSavedYet =>
      'Save the file before moving on. It exists only on this screen, and it is the only copy of half your key.';

  @override
  String get onboardRestoreCertificateBody =>
      'Your identity keeps its original address. Chat history requires an archive or another device.';

  @override
  String get onboardRestorePickCertificate => 'Choose the certificate file';

  @override
  String get onboardRestoreCertificateFromFile => 'Chosen from a file';

  @override
  String get onboardRestoreCertificateAnother => 'Choose a different one';

  @override
  String onboardRestoreCertificateChosen(String id) {
    return 'Certificate for identity $id…';
  }

  @override
  String get onboardRestoreCodeLabel => 'Recovery code';

  @override
  String get onboardRestoreCodeHint =>
      'Enter your own code or the one generated by xVeil.';

  @override
  String get onboardRestorePasteCertificate => 'Or paste the certificate';

  @override
  String get onboardRestorePasteCertificateHint =>
      'Text beginning with xveil-recovery:v1: or xveil-recovery:v2: — line breaks and a label in front are fine.';

  @override
  String get onboardRestoreCodeRefused =>
      'This code did not work. Check the code and certificate.';

  @override
  String get onboardRestoreCertificateSubmit => 'Restore from the certificate';

  @override
  String get onboardRestoreCertificateBad =>
      'That file is not an xVeil recovery certificate, or it is damaged.';

  @override
  String get onboardContainerInUse =>
      'This password opens a container that is already on this device, with an identity in it. Go back and choose \"Open a container already on this device\" — setting up over it would replace that identity, and it cannot be brought back.';

  @override
  String get onboardOpenExisting => 'Open a container already on this device';

  @override
  String get onboardOpenExistingSub =>
      'If setup was started over, the data is still here and its password still opens it';

  @override
  String get onboardOpenExistingBody =>
      'Opening the setup or recovery screen keeps your data intact.\nEnter the password for the container already on this device.\nIf the container is missing or the password is incorrect, nothing opens.\nThis screen does not reveal whether an identity exists or can be opened.';

  @override
  String get onboardOpenExistingSubmit => 'Open';

  @override
  String get onboardOpenExistingFailed =>
      'That password opened nothing on this device.';

  @override
  String get onboardRestoreFromArchive => 'Restore from an archive';

  @override
  String get onboardRestoreFromArchiveSub =>
      'A file this identity wrote on another device, with the identity inside';

  @override
  String get onboardArchiveTitle => 'Become this device again';

  @override
  String get onboardArchiveBody =>
      'Choose the archive you exported with “Include identity”. This install takes the identity from it now; the conversations and files are merged afterwards, from the same file.';

  @override
  String get onboardArchivePick => 'Choose the archive';

  @override
  String onboardArchiveChosen(String id, String when) {
    return 'Identity $id…, written $when';
  }

  @override
  String get onboardArchiveNoIdentity =>
      'This archive carries no identity. Restore with your certificate or your 24 words first, then merge this file from Settings → Data transfer.';

  @override
  String get onboardArchiveBad =>
      'That file is not an xVeil archive, or it is damaged.';

  @override
  String get onboardArchivePasswordLabel => 'Archive password';

  @override
  String get onboardArchiveSecretPhrase => 'The 24 words of this identity';

  @override
  String get onboardArchiveSecretWhy =>
      'The archive carries the identity key locked. This is the secret that opens it — not the archive password, which only unwraps the file.';

  @override
  String get onboardArchiveNoCredential =>
      'This archive contains only a device key. If the original device had a separate identity key, this archive cannot restore that identity. Check that this is the address you expect, or restore from the identity’s recovery certificate instead.';

  @override
  String get onboardArchiveIdentityMismatch =>
      'The archive’s address does not match its device configuration or its recovery credential. Restoring it would create a different identity. Choose another archive or restore from the recovery certificate.';

  @override
  String onboardArchiveLegacyOwner(String address) {
    return 'This older archive identifies the device, not the identity. The recovery credential opens the identity with address $address. Continue only if this is the identity you intended to recover.';
  }

  @override
  String get onboardArchiveUnlock => 'Unlock this archive';

  @override
  String get onboardArchiveContinue => 'Take the identity from this archive';

  @override
  String get onboardArchiveMergeLater =>
      'Your conversations are not here yet. Open Settings → Account → Data transfer → Import and choose the same archive to merge them in.';

  @override
  String devicesRevokeTitle(String device) {
    return 'Revoke $device?';
  }

  @override
  String get devicesRelinkRevoked =>
      'This device was revoked. Its old key can never be trusted again — reset the device and link it with a freshly created key.';

  @override
  String get devicesRevokeKeyStillCertified =>
      'Not revoked: the identity document still certifies this device\'s key. Use the credential that owns the identity and try again.';

  @override
  String get devicesRevokeFailed => 'Could not complete device revocation.';

  @override
  String get devicesRevokePublishFailed =>
      'Device removed locally. Publication of the revocation could not be confirmed.';

  @override
  String get devicesIdentityRefreshTimedOut =>
      'Timed out waiting for the node to confirm the identity document. Try again.';

  @override
  String get devicesDocumentNotAmended =>
      'Not linked: the identity document could not be updated, so the device was left out. Use the credential that owns this identity and try again.';

  @override
  String get devicesOperationFailed => 'Could not complete device linking';

  @override
  String get devicesCancelPending => 'Cancel waiting';

  @override
  String get devicesRecoverySection => 'All devices lost';

  @override
  String get devicesCreateRecovery => 'Create recovery certificate';

  @override
  String get devicesCreateRecoveryHint =>
      'Preserves the same sovereign node ID if every linked device is lost';

  @override
  String get devicesRecover => 'Recover device registry';

  @override
  String get devicesRecoverHint =>
      'Use a certificate and its separately stored recovery code on a fresh registry';

  @override
  String get devicesCertificate => 'Recovery certificate';

  @override
  String get devicesCertificateHint =>
      'Paste the complete recovery certificate (v1 or v2).';

  @override
  String get devicesCertificateReady => 'Recovery certificate created';

  @override
  String get devicesCertificateWarning =>
      'Anyone with both values controls your sovereign device identity. Store the certificate and code separately. The code is shown only now.';

  @override
  String get devicesCopyCertificate => 'Copy certificate';

  @override
  String get devicesSaveCertificateInFolder => 'Choose a folder and save .xvrc';

  @override
  String get devicesSaveCertificate => 'Save to file';

  @override
  String get devicesNoBackupTitle => 'Check your certificate backup';

  @override
  String get devicesRosterUnavailable => 'The device list could not be loaded.';

  @override
  String get deviceDelegationExpiredHeadline =>
      'Device credential expired according to the local clock';

  @override
  String get deviceDelegationExpiredDetail =>
      'According to this device’s clock, the identity membership credential has expired. Check the date and time first. If they are correct, reachable network nodes will reject an expired credential. Enter the identity recovery secret to renew it. The app unlock password is not this secret.';

  @override
  String get deviceDelegationClockChangedTitle => 'Check the date and time';

  @override
  String get deviceDelegationClockChangedBody =>
      'The clock may already have been wrong at startup. Check the reading before renewing. If it is incorrect, cancel renewal, correct the clock and restart xVeil.';

  @override
  String get deviceDelegationClockConfirm => 'Confirm date and time';

  @override
  String get deviceDelegationNotYetValidHeadline =>
      'Device credential is not yet valid';

  @override
  String get deviceDelegationNotYetValidDetail =>
      'The signed device credential has not yet become valid according to this device’s clock. Check the date and time; enable automatic clock synchronization if available. Correct the clock before renewing the credential.';

  @override
  String get deviceDelegationUnavailableHeadline =>
      'Device credential cannot be checked';

  @override
  String get deviceDelegationTimeUnavailableHeadline =>
      'Certificate time is not confirmed';

  @override
  String get deviceDelegationTimeUnavailableDetail =>
      'Veil is waiting for a verified time interval to check the device certificate. It will retry automatically.';

  @override
  String get deviceDelegationUnavailableDetail =>
      'The device credential could not be read or verified for this identity and device. This does not establish that the network nodes are unreachable. Check My devices.';

  @override
  String get identityMaterialUnavailableDetail =>
      'The saved identity data could not be reconstructed. The node was not started, so it will not connect using a different identity address. Keep the local data and recover this identity from its saved archive or recovery certificate.';

  @override
  String get deviceDelegationRecoveryUnavailable =>
      'The recovery credential could not be read. Check the identity’s recovery data before trying to renew again.';

  @override
  String get deviceDelegationRenewedRestart =>
      'The renewed credential is saved, but the running node did not confirm it. Restart xVeil to apply it.';

  @override
  String get devicesDelegationExpiringTitle => 'This device needs renewing';

  @override
  String get devicesDelegationExpiringBody =>
      'Its certificate of membership runs out soon. Enter your secret once and it is renewed — the device keeps its key and its address.';

  @override
  String get devicesRenewNow => 'Renew';

  @override
  String get devicesRenewed => 'Renewed. This device is vouched for again.';

  @override
  String get devicesRenewFailed =>
      'Could not renew. Check the secret and try again.';

  @override
  String get devicesNoBackupBody =>
      'This device has no record of saving the certificate to a file. If you have the file, check it and its separately stored code. Otherwise, tap here to save the certificate.';

  @override
  String get devicesCertificateSaved =>
      'Saved. Keep the recovery code or password separate from the certificate.';

  @override
  String get devicesLoadCertificate => 'Load from file';

  @override
  String get devicesCopyCode => 'Copy recovery code';

  @override
  String devicesCertificateCopiedClears(int seconds) {
    return 'Certificate copied. The clipboard will be cleared in $seconds seconds.';
  }

  @override
  String devicesCodeCopiedClears(int seconds) {
    return 'Recovery code copied. The clipboard will be cleared in $seconds seconds.';
  }

  @override
  String devicesTokenCopiedClears(int seconds) {
    return 'Setup token copied. The clipboard will be cleared in $seconds seconds.';
  }

  @override
  String get devicesRecovered =>
      'Device registry recovered with the same sovereign node ID';

  @override
  String get devicesFreshRegistryRequired =>
      'Recovery requires a fresh device registry';

  @override
  String get actionReject => 'Reject';

  @override
  String cloudDocumentInvites(int count) {
    return 'Shared document invitations ($count)';
  }

  @override
  String cloudDocumentInviteFrom(String sender) {
    return 'Invitation from $sender';
  }

  @override
  String cloudDocumentInviteKind(String kind) {
    return 'Encrypted $kind document · inactive until accepted';
  }

  @override
  String get cloudDocumentAdopted => 'Shared document added';

  @override
  String get cloudDocumentReplaceHistoryTitle => 'Replace the local version?';

  @override
  String get cloudDocumentReplaceHistoryBody =>
      'The invitation does not contain all changes saved on this device. Cancel to keep the local version and copy any important content before accepting. Replacing it discards these local changes.';

  @override
  String get cloudDocumentReplaceHistory => 'Replace local version';

  @override
  String get cloudRichGrantSuspended =>
      'Access or saved state changed. Your unsaved draft is kept here; copy it before closing.';

  @override
  String get cloudDocumentAdoptFailed => 'The invitation could not be verified';

  @override
  String get cloudDocumentRejected => 'Invitation removed';

  @override
  String get cloudSharedNew => 'New shared document';

  @override
  String cloudSharedDocuments(int count) {
    return 'Shared documents ($count)';
  }

  @override
  String cloudSharedDocument(String kind, String id) {
    return 'Shared $kind · $id';
  }

  @override
  String cloudSharedMembers(int count, int epoch, String role) {
    return '$count members · epoch $epoch · $role';
  }

  @override
  String get cloudSharedPickContact => 'Invite an accepted contact';

  @override
  String get cloudSharedRole => 'Document role';

  @override
  String get cloudSharedRoleOwner => 'Owner';

  @override
  String get cloudSharedRoleEditor => 'Editor';

  @override
  String get cloudSharedRoleViewer => 'Viewer';

  @override
  String get cloudSharedCreated =>
      'Shared document created and invitation queued';

  @override
  String get cloudSharedRecoveredSnapshot =>
      'The current saved state could not be confirmed. The readable saved version is shown read-only. Try again to read the current state.';

  @override
  String get cloudSharedReadFailed =>
      'Could not read the saved shared documents. Try again.';

  @override
  String get cloudSharedFailed => 'Could not update the shared document';

  @override
  String get cloudSharedPartial =>
      'Saved locally, but delivery was not queued for every member';

  @override
  String get cloudSharedAddMember => 'Add member';

  @override
  String get cloudSharedRevoke => 'Revoke access';

  @override
  String cloudSharedRevokeTitle(String member) {
    return 'Revoke access for $member?';
  }

  @override
  String get cloudSharedRotate => 'Rotate encryption key';

  @override
  String get cloudSharedRotateTitle =>
      'Rotate the document key for every member?';

  @override
  String get cloudSharedCompact => 'Compact history';

  @override
  String get cloudSharedCompactTitle =>
      'Ask current editors to confirm the exact synchronized state, then automatically replace the old encrypted history with a signed checkpoint? Offline editors will safely delay compaction. Current content, access and edit continuity are preserved.';

  @override
  String get cloudSharedResend => 'Resend invitation';

  @override
  String get cloudSharedQueued => 'Update queued';

  @override
  String get cloudRichTitle => 'Shared note';

  @override
  String get cloudRichCollaborative => 'Encrypted collaborative editing';

  @override
  String get cloudRichReadOnly => 'Read-only access';

  @override
  String get cloudRichManage => 'Members and access';

  @override
  String get cloudRichSave => 'Save';

  @override
  String get cloudRichSaved => 'Shared note saved and queued';

  @override
  String get cloudRichFailed => 'The shared note could not be updated';

  @override
  String get cloudRichHint => 'Write together…';

  @override
  String get cloudRichRemotePending =>
      'A remote change arrived while you were editing. Saving preserves both changes.';

  @override
  String get cloudRichRecovered =>
      'An offline edit survived a concurrent deletion and was recovered here.';

  @override
  String get cloudRichInvalid =>
      'An authenticated but invalid edit was kept inert.';

  @override
  String get cloudRichDelete => 'Delete visible version';

  @override
  String get cloudRichDeleteTitle => 'Delete the version visible here?';

  @override
  String get cloudRichDeleteBody =>
      'This deletion covers only changes already visible on this device. A concurrent offline edit is preserved and will reappear for review instead of being lost.';

  @override
  String get cloudRichDeleted =>
      'Visible version deleted; concurrent edits remain recoverable';

  @override
  String get cloudRichBold => 'Bold';

  @override
  String get cloudRichItalic => 'Italic';

  @override
  String get cloudRichUnderline => 'Underline';

  @override
  String get cloudRichStrike => 'Strikethrough';

  @override
  String get cloudRichCode => 'Inline code';

  @override
  String get cloudRichParagraph => 'Paragraph';

  @override
  String get cloudRichHeading1 => 'Heading 1';

  @override
  String get cloudRichHeading2 => 'Heading 2';

  @override
  String get cloudRichQuote => 'Quote';

  @override
  String get cloudRichBullet => 'Bullet';

  @override
  String get cloudRichCodeBlock => 'Code block';

  @override
  String get cloudSharedPickKind => 'Shared document type';

  @override
  String get cloudKindNote => 'Note';

  @override
  String get cloudKindTasks => 'Task list';

  @override
  String get cloudKindCalendar => 'Calendar';

  @override
  String get cloudKindFiles => 'Shared folder';

  @override
  String get cloudTasksTitle => 'Shared tasks';

  @override
  String get cloudCalendarTitle => 'Shared calendar';

  @override
  String get cloudCollectionCollaborative =>
      'Encrypted collaborative collection';

  @override
  String get cloudCollectionEmptyTasks => 'No tasks yet';

  @override
  String get cloudCollectionEmptyEvents => 'No events yet';

  @override
  String get cloudTaskAdd => 'Add task';

  @override
  String get cloudTaskEdit => 'Edit task';

  @override
  String get cloudTaskTitle => 'Task';

  @override
  String get cloudTaskNotes => 'Notes';

  @override
  String get cloudTaskDue => 'Due date';

  @override
  String get cloudTaskNoDue => 'No due date';

  @override
  String get cloudEventAdd => 'Add event';

  @override
  String get cloudEventEdit => 'Edit event';

  @override
  String get cloudEventTitle => 'Event';

  @override
  String get cloudEventStart => 'Starts';

  @override
  String get cloudEventEnd => 'Ends';

  @override
  String get cloudEventAllDay => 'All day';

  @override
  String get cloudEventLocation => 'Location';

  @override
  String get cloudCollectionDelete => 'Delete';

  @override
  String cloudCollectionDeleteTitle(String title) {
    return 'Delete \"$title\"?';
  }

  @override
  String get cloudCollectionSaved => 'Change saved and queued';

  @override
  String get cloudCollectionFailed => 'Could not update this shared collection';

  @override
  String get cloudCollectionInvalidRange =>
      'The event must end after it starts';

  @override
  String get cloudCollectionInvalid =>
      'An authenticated but invalid change was kept inert.';

  @override
  String get spaceRulesTitle => 'Community rules';

  @override
  String get spaceRulesEmpty => 'This community has not published rules yet.';

  @override
  String get spaceRulesPublish => 'Publish rules';

  @override
  String spaceRulesPublishVersion(int version) {
    return 'Publish rules version $version';
  }

  @override
  String get spaceRulesFullText => 'Full rules';

  @override
  String get spaceRulesSummary => 'Short summary';

  @override
  String get spaceRulesEffectiveDate => 'Effective date';

  @override
  String spaceRulesEffective(String date) {
    return 'Effective $date';
  }

  @override
  String spaceRulesVersion(int version) {
    return 'Version $version';
  }

  @override
  String get spaceRulesAccept => 'Accept rules';

  @override
  String get spaceRulesAccepted => 'Rules accepted';

  @override
  String get spaceRulesAcceptanceRequired =>
      'Please review and accept the current rules';

  @override
  String get spaceRulesHistory => 'Previous versions';

  @override
  String get spaceModerationTitle => 'Moderation';

  @override
  String get spaceModerationEmpty =>
      'No moderation actions have been recorded.';

  @override
  String get spaceModerationAdd => 'New moderation action';

  @override
  String get spaceModerationTarget => 'Member';

  @override
  String get spaceModerationAction => 'Action';

  @override
  String get spaceModerationReason => 'Reason';

  @override
  String get spaceModerationDuration => 'Duration';

  @override
  String get spaceModerationNoExpiry => 'Until revoked';

  @override
  String get spaceModerationOneHour => '1 hour';

  @override
  String get spaceModerationOneDay => '24 hours';

  @override
  String get spaceModerationOneWeek => '7 days';

  @override
  String get spaceModerationActive => 'Active';

  @override
  String get spaceModerationExpired => 'Expired';

  @override
  String get spaceModerationRevoked => 'Revoked';

  @override
  String get spaceModerationRevoke => 'Revoke action';

  @override
  String get spaceModerationRevokeReason => 'Reason for revocation';

  @override
  String get spaceModerationWarning => 'Warning';

  @override
  String get spaceModerationDeleteMessage => 'Remove message';

  @override
  String get spaceModerationDeletePost => 'Remove publication';

  @override
  String get spaceModerationRestrictPublishing =>
      'Temporarily restrict publications';

  @override
  String get spaceModerationRestrictMessages => 'Prevent sending messages';

  @override
  String get spaceModerationRestrictVoice => 'Prevent joining voice channels';

  @override
  String get spaceModerationMute => 'Mute messages and voice';

  @override
  String get spaceModerationTimeout => 'Timeout';

  @override
  String get spaceModerationTemporaryBan => 'Temporary ban';

  @override
  String get spaceModerationPermanentBan => 'Permanent ban';

  @override
  String spaceModerationUntil(String date) {
    return 'Until $date';
  }

  @override
  String get spaceModerationAppealsTitle => 'Moderation appeals';

  @override
  String get spaceModerationAppealAction => 'Appeal';

  @override
  String get spaceModerationAppealDialogTitle => 'Appeal moderation action';

  @override
  String get spaceModerationAppealText =>
      'Explain why this action should be reviewed';

  @override
  String get spaceModerationAppealSent => 'Appeal sent';

  @override
  String get spaceModerationAppealPending => 'Awaiting review';

  @override
  String get spaceModerationAppealRejected => 'Appeal rejected';

  @override
  String get spaceModerationAppealRevoked => 'Action revoked after review';

  @override
  String get spaceModerationAppealAcknowledged =>
      'Appeal accepted; removed content cannot be restored';

  @override
  String spaceModerationAppealFrom(String node) {
    return 'Appeal from $node';
  }

  @override
  String get spaceModerationAppealReview => 'Review appeal';

  @override
  String get spaceModerationAppealDecisionReason => 'Decision explanation';

  @override
  String get spaceModerationAppealDecisionReject => 'Uphold action';

  @override
  String get spaceModerationAppealDecisionRevoke => 'Revoke action';

  @override
  String get spaceModerationAppealDecisionAcknowledge =>
      'Accept without restoration';

  @override
  String get spaceAbuseReportAction => 'Report';

  @override
  String get spaceAbuseReportDialogTitle => 'Report a violation';

  @override
  String get spaceAbuseReportCategory => 'Report reason';

  @override
  String get spaceAbuseReportCategorySpam => 'Spam or fraud';

  @override
  String get spaceAbuseReportCategoryHarassment => 'Harassment or abuse';

  @override
  String get spaceAbuseReportCategoryViolence => 'Violence or threats';

  @override
  String get spaceAbuseReportCategorySexualContent => 'Sexual content';

  @override
  String get spaceAbuseReportCategoryIllegalContent => 'Illegal content';

  @override
  String get spaceAbuseReportCategoryMisinformation => 'Harmful misinformation';

  @override
  String get spaceAbuseReportCategoryOther => 'Other';

  @override
  String get spaceAbuseReportDetails => 'Details (optional)';

  @override
  String get spaceAbuseReportDetailsRequired =>
      'Add details when choosing Other';

  @override
  String get spaceAbuseReportSent => 'Report sent to moderators';

  @override
  String get spaceAbuseReportsTitle => 'Reports';

  @override
  String spaceAbuseReportFrom(String node) {
    return 'Report from $node';
  }

  @override
  String get spaceAbuseReportPost => 'Publication';

  @override
  String get spaceAbuseReportComment => 'Comment';

  @override
  String get spaceAbuseReportOpenContent => 'Open content';

  @override
  String get spaceAbuseReportReview => 'Review report';

  @override
  String get spaceAbuseReportDecisionReason => 'Decision explanation';

  @override
  String get spaceAbuseReportDecisionDismiss => 'Dismiss report';

  @override
  String get spaceAbuseReportDecisionResolve => 'Mark resolved';

  @override
  String get spaceAbuseReportDecisionRemove => 'Remove content';

  @override
  String get spaceAbuseReportPending => 'Awaiting review';

  @override
  String get spaceAbuseReportDismissed => 'No violation found';

  @override
  String get spaceAbuseReportResolved => 'Resolved';

  @override
  String get spaceAbuseReportRemoved => 'Content removed';

  @override
  String get profileTitle => 'Profiles';

  @override
  String get profileSettingsHint =>
      'Run a separate installation from its own container';

  @override
  String get profileExplainer =>
      'A profile is a separate installation: its own container, its own password, its own identities. Nothing is shared between profiles. Use one to keep a test build away from your real data.';

  @override
  String get profileDefaultName => 'Default (production)';

  @override
  String get profileRunningNow => 'Running now';

  @override
  String get profileChoiceNotSaved => 'Could not save the profile choice.';

  @override
  String get profileRestartRequired => 'Restart xVeil to switch profile';

  @override
  String get profileSwitchNote =>
      'The chosen profile is remembered and applies on the next launch. On desktop you can also pass --profile <name>; on a phone, set XVEIL_PROFILE before launch.';

  @override
  String get profileCreateTitle => 'New profile';

  @override
  String get profileCreateFailed => 'Could not create the profile.';

  @override
  String get profileNameHint => 'for example: testing';

  @override
  String get profileNameRule =>
      'Lower-case letters, digits, dot, dash, underscore. Up to 32 characters.';

  @override
  String get profileRevealed => 'Profiles unlocked';

  @override
  String get commonCreate => 'Create';

  @override
  String get folderSyncTitle => 'Folder sync';

  @override
  String get folderSyncHint =>
      'Mirror a folder on this computer with a folder in Storage';

  @override
  String get folderSyncEmpty => 'No folders are being mirrored yet.';

  @override
  String get folderSyncRegistryLoading => 'Reading saved folder sync settings…';

  @override
  String get folderSyncRegistryUnreadable =>
      'Could not read the saved folder sync list. No changes were written. Try again.';

  @override
  String get folderSyncHistoryUnreadable =>
      'Could not read this folder’s sync history. Sync is paused for this folder until the history can be read.';

  @override
  String get folderSyncChangeFailed =>
      'Could not save the folder sync change. Check storage and try again.';

  @override
  String get folderSyncAdd => 'Add a folder';

  @override
  String get folderSyncRunNow => 'Sync now';

  @override
  String get folderSyncStopUnreadable =>
      'Stop mirroring this folder? This action does not delete local or cloud files. Its unreadable sync history will be kept. You can add the folder again as a new pair.';

  @override
  String get folderSyncRemove => 'Stop mirroring';

  @override
  String get folderSyncNever => 'Not synced yet';

  @override
  String folderSyncRefused(String reason) {
    return 'Stopped: $reason';
  }

  @override
  String get folderSyncConflictsTitle => 'Needs your decision';

  @override
  String get folderSyncConflictExplain =>
      'This file changed here and in Storage at the same time. Nothing was overwritten. Choose which copy to keep, then sync again.';

  @override
  String get folderSyncKeepLocal => 'Keep the one on this computer';

  @override
  String get folderSyncKeepCloud => 'Keep the one in Storage';

  @override
  String get folderSyncCloudRoot => 'Storage root';

  @override
  String get folderSyncBusy => 'Syncing…';

  @override
  String get folderSyncDeleteWarning =>
      'Deleting a file here deletes it in Storage too.';

  @override
  String get folderSyncNotAddedTitle => 'This folder was not added';

  @override
  String folderSyncNotAdded(String reason) {
    return '$reason. Nothing was mirrored and nothing on this computer was changed. Choose a different folder — one inside your home folder, where only your own account can write.';
  }

  @override
  String get folderSyncRefusedOverlap =>
      'it overlaps a folder that is already synced';

  @override
  String folderSyncRefusedUnresolvable(String path, String detail) {
    return 'the real location behind $path could not be resolved ($detail)';
  }

  @override
  String folderSyncRefusedUnreadable(String path) {
    return 'the permissions of $path could not be read';
  }

  @override
  String get folderSyncAclReadRisk =>
      'The accounts below have access to this folder. Review who may see files synced from the cloud.';

  @override
  String folderSyncWriteAccessDenied(String path) {
    return 'The operating system denied writing or deleting $path. Check the folder and file permissions.';
  }

  @override
  String folderSyncWriteCannotVerify(String path) {
    return 'xVeil could not save or remove $path. Check that the folder is available and your account can write to it.';
  }

  @override
  String get folderSyncScanAccessDenied =>
      'The operating system denied access to this folder or its sync files. Check the permissions or ask your administrator.';

  @override
  String get folderSyncScanUnavailable =>
      'xVeil could not open or verify this folder for sync. Check that the folder and drive are available, then try again.';

  @override
  String get folderSyncScanBusy =>
      'Another operation is using the folder. Try again when it finishes.';

  @override
  String get folderSyncScanRootChanged =>
      'The folder changed during the check. Check the path and try again.';

  @override
  String folderSyncReadAccessDenied(String path) {
    return 'The operating system denied access to $path. Check the file’s permissions or ask your administrator.';
  }

  @override
  String folderSyncReadCannotVerify(String path) {
    return 'xVeil could not verify a safe read of $path. Check that the folder is available and the file is inside it.';
  }

  @override
  String get folderSyncAclRisk =>
      'The accounts below can change files in this folder. Their edits may be synced to the cloud. Deletions will not propagate for this folder.';

  @override
  String get folderSyncAclAccept => 'Allow sync for these permissions';

  @override
  String get folderSyncAclReview => 'Review folder permissions';

  @override
  String get folderSyncRefusedPathChanged =>
      'This path no longer points to the folder you approved. To sync the new folder, remove this pair and add the folder again.';

  @override
  String folderSyncRefusedWritable(String path) {
    return '$path can be written by other accounts on this computer, so what is mirrored into it could be redirected somewhere else';
  }

  @override
  String get settingsCopyDiagnostics => 'Copy diagnostic report';

  @override
  String get settingsCopyDiagnosticsHint =>
      'Diagnostic build. Startup stages and network and call counters are kept until the app closes. Includes the current system time at export. No message text, keys, addresses or filenames. Send only if you choose to.';

  @override
  String get settingsSaveDiagnostics => 'Save diagnostic report';

  @override
  String get settingsDiagnosticsSaved => 'Diagnostic report saved';

  @override
  String get settingsDiagnosticsSaveFailed =>
      'Could not save the report. You can copy it instead.';

  @override
  String get settingsCopyErrors => 'Copy error report';

  @override
  String get settingsCopyErrorsHint =>
      'A JSON summary of recent failures: error types and code locations only — no error text, contacts or identity.';

  @override
  String settingsCopyErrorsDone(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count failures',
      one: '1 failure',
      zero: 'no failures recorded',
    );
    return 'Error report copied ($_temp0)';
  }

  @override
  String get errorLoadFailed => 'Couldn\'t load this';

  @override
  String get errorLoadFailedHint =>
      'The details are in Settings → Copy error report.';

  @override
  String get firstModelsTitle => 'Speech recognition and translation';

  @override
  String firstModelsBody(String settings, String data) {
    return 'Download models to transcribe voice messages and translate chats on your device.\n\nYou can also download them later in $settings → $data.';
  }

  @override
  String get firstModelsLater => 'Later';

  @override
  String get voiceModelDownload => 'Download the speech model';

  @override
  String get voiceModelSize => '57 MB, once for the whole app';

  @override
  String get voiceModelDownloading => 'Downloading the speech model…';

  @override
  String get voiceModelFailed => 'Download failed — tap to retry';

  @override
  String get voiceModelInstalled => 'Speech model installed';

  @override
  String get voiceModelRemove => 'Remove the speech model';

  @override
  String get voiceModelRemoveHint =>
      'Frees 57 MB. Transcription stops working until you fetch it again.';

  @override
  String get modelBundleTranslate => 'Translation model';

  @override
  String get modelBundleSpeech => 'Speech model';

  @override
  String get modelBundleDownload => 'Download';

  @override
  String get modelBundleInstall => 'Install';

  @override
  String get modelBundleInstalling => 'Installing…';

  @override
  String get modelBundleInstalled => 'Installed';

  @override
  String get modelBundleFailed => 'Could not install';

  @override
  String get modelBundleMissing => 'the file is not on this device';

  @override
  String get modelBundleTooLarge => 'the file is too large to install';

  @override
  String get modelBundleTrust =>
      'A model decides what this app says other people wrote. Install one only from someone you trust.';

  @override
  String get voiceModelImport => 'Install from a file…';

  @override
  String get voiceModelImportHint =>
      'A .veilaudio file, if someone has already downloaded it';

  @override
  String get translationModels => 'Translation languages';

  @override
  String get translationModelsNone => 'No languages installed';

  @override
  String get translationModelsImport => 'Install from a file…';

  @override
  String get translationModelsImporting => 'Installing…';

  @override
  String get translationModelsFailed => 'This file could not be installed';

  @override
  String get translationModelsRemove => 'Remove this language';

  @override
  String get translationModelsShare => 'Share model file';

  @override
  String get translationModelsExport => 'Export .veiltranslate';

  @override
  String get translationModelsExported =>
      'Model file saved. You can send it as an ordinary chat attachment.';

  @override
  String get translationModelsExportFailed => 'Could not export the model file';

  @override
  String get translationModelsHint =>
      'Get a .veiltranslate file from a GitHub release or a contact. Each direction needs its own file.';

  @override
  String get translationGithubTitle => 'Download languages from GitHub';

  @override
  String get translationGithubTileHint =>
      'Published .veiltranslate files in xVeil releases';

  @override
  String get translationGithubHint =>
      'Choose a direction. The download is checked against the release SHA-256 before installation.';

  @override
  String get translationGithubEmpty =>
      'No .veiltranslate files have been published in xVeil releases yet. You can get one from a contact and install it here.';

  @override
  String get translationGithubFailed => 'Could not load models from GitHub';

  @override
  String get translationGithubNoStorage =>
      'No storage is available for models on this device';

  @override
  String get translationGithubSourceLicense =>
      'Source and license in release notes';

  @override
  String get translationGithubOpenFailed => 'Could not open the release page';

  @override
  String get voiceModelResume => 'Continue downloading';

  @override
  String voiceModelResumeAt(int percent) {
    return '$percent% already downloaded';
  }

  @override
  String get voiceModelCancel => 'Stop';

  @override
  String get identityDamagedTitle =>
      'This space opened, but its identity is damaged';

  @override
  String get identityDamagedBody =>
      'Your password was right — the container unlocked. What it holds where your identity should be cannot be read. This app will not go on and act as if you were someone new.';

  @override
  String get identityDamagedUntouched =>
      'Nothing was changed or overwritten. Your data is still in the container exactly as it was found.';

  @override
  String get identityDamagedBack => 'Back to the lock screen';

  @override
  String get backupNotExcludedTitle =>
      'This device may be copying your data into its backup';

  @override
  String backupNotExcludedBody(String reason) {
    return 'xVeil asks the system to keep its container out of iCloud and computer backups. On this device that did not take effect ($reason). Your data stays encrypted, but a backup could show that this app holds an identity, and a copy of it could be attacked away from your phone. Turning off backup for xVeil in the system settings closes it.';
  }

  @override
  String devicesLastSeen(String when) {
    return 'Last seen $when';
  }

  @override
  String get devicesNeverSeen => 'No connection recorded on this device yet';

  @override
  String get devicesPairRestartFailed =>
      'Could not link devices: the phone did not start under the joined identity. Open the app on the phone and try linking again.';

  @override
  String get devicesAwayLong => 'Away a long time — consider unlinking';

  @override
  String devicesUnlinkOfferTitle(String device) {
    return '$device has not been in touch for over a month';
  }

  @override
  String get devicesUnlinkOfferBody =>
      'If it is gone for good, unlink it: its key stops being accepted and nothing more is sent to it. Messages still waiting for it are dropped.';

  @override
  String get devicesUnlinkAction => 'Unlink';

  @override
  String settingsDevicesUnlinkOffer(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          '$count devices have been away for over a month — they can be unlinked',
      one: '1 device has been away for over a month — it can be unlinked',
    );
    return '$_temp0';
  }

  @override
  String get callNotificationIncoming => 'Incoming xVeil call';

  @override
  String get callNotificationDialing => 'Calling with xVeil';

  @override
  String get callNotificationActive => 'xVeil call in progress';

  @override
  String get callNotificationGroupIncoming => 'Incoming xVeil group call';

  @override
  String get callNotificationGroup => 'xVeil group call';

  @override
  String get chatListWantsToConnect => 'wants to connect';

  @override
  String get chatListRequestSent => 'request sent';

  @override
  String get chatListBlocked => 'blocked';

  @override
  String get agoJustNow => 'just now';

  @override
  String agoMinutes(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count minutes ago',
      one: '1 minute ago',
    );
    return '$_temp0';
  }

  @override
  String agoHours(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count hours ago',
      one: '1 hour ago',
    );
    return '$_temp0';
  }

  @override
  String agoDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count days ago',
      one: '1 day ago',
    );
    return '$_temp0';
  }

  @override
  String agoMonths(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count months ago',
      one: '1 month ago',
    );
    return '$_temp0';
  }

  @override
  String agoYears(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count years ago',
      one: '1 year ago',
    );
    return '$_temp0';
  }

  @override
  String folderSyncLastPass(String when) {
    return 'Last synced $when';
  }

  @override
  String get inviteAcceptsHint => 'An invite link, or @name';

  @override
  String get chatTranslate => 'Translate';

  @override
  String get chatTranslating => 'Translating…';

  @override
  String get chatTranslateFailed => 'Translation failed — tap to retry';

  @override
  String get chatTranslationShowOriginal => 'Show original';

  @override
  String get chatTranslateInto => 'Translate into…';

  @override
  String get modelProvenanceTitleMismatch =>
      'This model does not match the published one';

  @override
  String get modelProvenanceTitleUnknown => 'This model cannot be checked';

  @override
  String modelProvenanceBodyMismatch(String files) {
    return 'The hash of $files differs from the one built into this app. Either your contact\'s copy is not the published model, or it was altered. A model runs as input to the engine that reads your microphone and your messages.';
  }

  @override
  String get modelProvenanceBodyUnknown =>
      'This build has no reference hash for this model, so there is nothing to compare it against. That is not an accusation — it means the check cannot be made here.';

  @override
  String get modelProvenanceInstallAnyway => 'Install anyway';

  @override
  String get modelProvenanceLoadManually => 'Find and load it myself';

  @override
  String get modelProvenanceRisk => 'At your own risk.';

  @override
  String get modelSharingTitle => 'Answer contacts asking for models';

  @override
  String get modelSharingOn =>
      'Contacts can see which language and speech models you have, and ask for a copy.';

  @override
  String get modelSharingOff =>
      'Contacts get no answer. They cannot tell this from your having no models.';

  @override
  String get askContactsTitle => 'Which contacts have models?';

  @override
  String get askContactsWaiting =>
      'Only the model lists of contacts who reply appear here. To get a file, open their chat and ask them to send it. No reply does not mean they have no models.';

  @override
  String get askContactsAction => 'Find contacts with models';

  @override
  String get askContactsExplanation =>
      'Ask accepted contacts which translation and speech models they have. No files are transferred automatically.';

  @override
  String get modelProvenanceAskAnother => 'Ask another contact';

  @override
  String settingsApiTokenCopiedClears(int seconds) {
    return 'Token copied. The clipboard will be cleared in $seconds seconds.';
  }

  @override
  String get seedsChoiceTitle => 'How this device finds the network';

  @override
  String get seedsChoiceBody =>
      'xVeil has no central server and ships no list of entry nodes, so a new device needs one node it can reach before anything else happens. Choose whether this identity may look for one.';

  @override
  String get seedsUseBody =>
      'The app finds its own way in, with nothing to configure. It asks a public index nobody operates — the one BitTorrent uses — and whoever it asks learns the address this device connects from. Not who you are.';

  @override
  String get seedsDeclineBody =>
      'For this identity the app looks for nothing and asks nobody, so no stranger learns it exists. Other identities are unaffected. Nothing works until you add a node yourself: messages cannot be sent and none will arrive.';

  @override
  String get seedsChoiceChangeLater =>
      'You can change this later in Network settings.';

  @override
  String get seedsReofferTitle => 'This identity cannot reach the network';

  @override
  String get seedsReofferBody =>
      'You chose to use only nodes you add yourself, and none has been added. Until one is, no message can be sent or received. You can add your own node now, or let the app look for one — it asks a public index nobody operates, and whoever it asks learns the address this device connects from. Whichever you pick answers for this identity only.';

  @override
  String get seedsReofferUse => 'Look for nodes';

  @override
  String get seedsReofferKeep => 'Keep my choice';

  @override
  String get seedsReofferDontAsk => 'Don\'t show this again';

  @override
  String get seedsNoNodeTitle => 'No way to reach the network yet';

  @override
  String get seedsNoNodeBody =>
      'This identity does not look for nodes, so it needs a node of your own. Add one and the app will connect.';

  @override
  String get seedsNoNodeAction => 'Add my node';

  @override
  String get seedsRestartToApply =>
      'The choice is saved for this identity, but the running node could not be restarted. Close the app and open it again to connect.';

  @override
  String get seedsSaveFailed =>
      'That choice could not be saved. It applies to this session only.';

  @override
  String get dhtServeTitle => 'Help other nodes';

  @override
  String get dhtServeOnSub =>
      'This device stores some network records and helps other nodes find them. This increases background traffic.';

  @override
  String get dhtServeOffSub =>
      'Other nodes are asked to skip this device for storage and lookups. Fewer nodes share the load. Your chats keep working.';

  @override
  String get dhtServeSaveFailed => 'Could not save the setting';

  @override
  String get seedsSwitchTitle => 'Look for available nodes';

  @override
  String get seedsSwitchOnSub =>
      'On for this identity: the app finds the network on its own, by asking a public index nobody operates. Whoever it asks there learns the address this device connects from.';

  @override
  String get seedsSwitchOffSub =>
      'Off for this identity: only nodes you add yourself. Nothing connects until you add one. Your other identities are unaffected.';

  @override
  String get seedsSwitchSaveFailed =>
      'That change could not be saved, so it was not applied.';

  @override
  String get devicesPullHistory => 'Get data from this device';

  @override
  String get devicesPullHistoryHint =>
      'Linking only syncs from now on. This fills in what came before.';

  @override
  String get devicesPullTitle => 'What to bring over';

  @override
  String get devicesPullDepth => 'How much of each conversation';

  @override
  String get devicesPullDepthAll => 'Everything';

  @override
  String devicesPullDepthLast(int count) {
    return 'Last $count messages';
  }

  @override
  String get devicesPullAlso => 'Also bring';

  @override
  String get devicesPullCalls => 'Call journal';

  @override
  String get devicesPullReads => 'What was already read';

  @override
  String get devicesPullFiles => 'Files and photos';

  @override
  String get devicesPullFilesHint =>
      'Heavy. Without this the messages still arrive, just without their attachments.';

  @override
  String get devicesPullContactsAlways =>
      'Contacts and their statuses always come with it — without them this device turns away the next message each of them sends.';

  @override
  String get devicesPullConfirm => 'Ask';

  @override
  String devicesPullAsked(String device) {
    return 'Asked $device. What it sends appears here as it arrives — both devices have to be online.';
  }

  @override
  String get devicesPullNotSent =>
      'The request could not be posted to the device group.';

  @override
  String get devicesResendSetup => 'Send the encrypted setup again';

  @override
  String get devicesResendHint =>
      'For a device that is already linked but never received it';

  @override
  String get devicesSendUnreachable =>
      'The other device did not answer. Open xVeil there, wait for it to connect, then try again.';

  @override
  String get devicesSendNoTargets => 'No linked device to send to yet';

  @override
  String get networkBackgroundSetupFailed =>
      'Could not finish setting up background operation. Check it in the network settings.';

  @override
  String get networkBackgroundOfferBody =>
      'Allow background work to receive messages when the xVeil window is closed. Your session stays in memory and xVeil checks sign-in when you reopen it. Android shows a persistent notification and battery use may increase. On some phones, you may also need to remove battery restrictions or enable Autostart.\n\nChange your choice in Settings → Overlay network → Keep running in background.';

  @override
  String get networkBackgroundNeverAsk => 'Don\'t ask again';

  @override
  String get settingsStorageHardening => 'A masking step did not complete';

  @override
  String settingsStorageHardeningBody(String detail) {
    return 'One commit was written without its usual disguise: $detail. The data is safe; what a snapshot of this file could reveal about that one write is not. Later writes are unaffected.';
  }

  @override
  String get settingsStorageHardeningDismiss => 'Got it';

  @override
  String get hardeningSyncNoticeTitle =>
      'Masking writes may not be on disk yet';

  @override
  String get hardeningSyncNoticeBody =>
      'Your data is saved. The extra writes that hide WHAT changed had not reached the disk when this was reported. If the device loses power before they do, a snapshot taken afterwards can show more than it should.';

  @override
  String get meetingPointsTitle => 'Where this identity looks';

  @override
  String get meetingPointDhtBitTorrent => 'BitTorrent\'s public index';

  @override
  String get mainlineSeedsTitle => 'Mainline DHT addresses';

  @override
  String get mainlineSeedsSummary =>
      'Optional. Use when starting without cached contacts or reachable bootstrap servers.';

  @override
  String get mainlineSeedsHelp =>
      'Ask a network operator or someone running a Mainline client for a DHT node’s public IP and UDP port. Enter up to three addresses, one per line. Nodes will see your IP. Leave blank for automatic discovery.';

  @override
  String get mainlineSeedsInvalid =>
      'Enter up to three distinct public IPs with ports from 1 to 65535. Enclose IPv6 in brackets.';

  @override
  String get meetingPointDhtBitTorrentSub =>
      'Millions of nodes nobody operates. The ones you ask learn the address this device connects from.';

  @override
  String get meetingPointLocalNetwork => 'This local network';

  @override
  String get meetingPointLocalNetworkSub =>
      'Only the wire in this building; it cannot leave the segment. Machines on it can see that this one is looking.';

  @override
  String get meetingPointNostr => 'Public Nostr relays';

  @override
  String get meetingPointNostrSub =>
      'Ordinary web servers on port 443, so it works where the other two are blocked. The relays you ask learn the address this device connects from.';

  @override
  String get meetingPointsAlwaysTitle => 'Keep looking once connected';

  @override
  String get meetingPointsAlwaysSub =>
      'Off: this identity asks only while it has no peer. On: it asks every time, which helps others find the network and costs you the asking.';

  @override
  String get meetingPointsSaveFailed =>
      'That change could not be saved, so it was not applied.';

  @override
  String get meetingPointsNoneChosen =>
      'No place chosen — this identity will find nothing by itself.';

  @override
  String get transferTitle => 'Transfer data';

  @override
  String get transferIntro =>
      'Write everything this identity holds to a file, and read it back on another device. Importing merges: what is missing is added, what is already here is left alone, and the newer of two versions wins.';

  @override
  String get transferExportTitle => 'Export';

  @override
  String transferContents(int contacts, int messages, int calls) {
    return '$contacts conversations, $messages messages, $calls calls';
  }

  @override
  String transferContentsGroups(int groups, int cloud) {
    return 'Groups and Spaces: $groups, cloud entries: $cloud';
  }

  @override
  String get transferContentsGroupsNote =>
      'Groups travel whole: members, history and the keys to read it. The device list does not — a restored device joins the way every device does.';

  @override
  String get transferIncludeFiles => 'Include files';

  @override
  String transferSizes(String without, String with_, int files) {
    return 'Without files about $without MB; with files about $with_ MB ($files files)';
  }

  @override
  String transferOversizeFiles(int count) {
    return '$count file(s) are larger than 64 MB and will be listed by name only.';
  }

  @override
  String get transferIncludeIdentity => 'Include the identity';

  @override
  String get transferIncludeIdentityHint =>
      'A clean install becomes this device from one archive. The identity key travels locked: restoring it needs the secret that opens it.';

  @override
  String get transferIdentityNeedsCode =>
      'To restore the identity from this archive you will need YOUR RECOVERY CODE — the one you kept beside the certificate. It is not in the file and it is not the archive password. Without it this archive restores the conversations and a different identity.';

  @override
  String get transferIdentityNeedsPhrase =>
      'To restore the identity from this archive you will need YOUR 24 WORDS. They are not in the file and they are not the archive password. Without them this archive restores the conversations and a different identity.';

  @override
  String get transferIdentityWarning =>
      'This file will BE your identity. Anyone who obtains it becomes you. Keep it as you would keep the 24 words — and prefer the password-protected export.';

  @override
  String get transferExportOpen => 'Save open';

  @override
  String get transferExportSealed => 'Save with a password';

  @override
  String get transferExportPasswordTitle => 'Password for the archive';

  @override
  String get transferPasswordLabel => 'Password';

  @override
  String get transferWorking => 'Working…';

  @override
  String get transferExportFailed =>
      'Could not save the archive. Check the destination and try again.';

  @override
  String get transferExportIdentityUnavailable =>
      'The keys needed to restore this identity are unavailable. Turn off “Include the identity” to save your conversations and files.';

  @override
  String get transferIdentitySwitched =>
      'You switched identity, so this was not carried out — it belongs to the identity it was started from.';

  @override
  String transferProgress(int done, int total) {
    return '$done of $total';
  }

  @override
  String transferExportDone(int records, int files, String mb) {
    return 'Written: $records records, $files files, $mb MB.';
  }

  @override
  String transferExportFilesSkipped(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'The archive is missing the contents of $count files.',
      one: 'The archive is missing the contents of 1 file.',
    );
    return '$_temp0';
  }

  @override
  String get transferImportTitle => 'Import';

  @override
  String get transferImportBody =>
      'Pick an archive written by this identity on another device. Nothing is applied until you confirm what is inside it.';

  @override
  String get transferImportPick => 'Choose a file';

  @override
  String get transferImportPasswordTitle => 'This archive is protected';

  @override
  String get transferImportConfirmTitle => 'Merge this archive?';

  @override
  String transferImportConfirmBody(
    String id,
    String when,
    int messages,
    int files,
  ) {
    return 'Identity $id…, written $when. It holds $messages messages and $files files. Existing data is kept; only what is missing is added.';
  }

  @override
  String get transferImportAction => 'Merge';

  @override
  String transferImportDone(int events, int files, int settings) {
    return 'Merged: $events entries, $files files restored, $settings settings filled in.';
  }

  @override
  String transferImportPartial(
    int events,
    int files,
    int settings,
    int failed,
  ) {
    return 'Merged: $events entries, $files files added, $settings settings filled in — but $failed could not be written. Try again; what did land is kept.';
  }

  @override
  String transferImportInterrupted(
    String reason,
    int events,
    int files,
    int settings,
  ) {
    return 'Import was interrupted. $reason Sent for merging: $events entries. Saved: $files files and $settings settings.';
  }

  @override
  String get transferRefusedOtherIdentity =>
      'This archive belongs to a different identity. Merging it would attribute somebody else’s messages to you.';

  @override
  String get transferImportProfileSaved => 'Profile information was saved.';

  @override
  String get transferRefusedHasIdentity =>
      'This archive carries an identity and this device already has one. Import it on a fresh install instead.';

  @override
  String get transferRefusedNotReady =>
      'The app is not ready to merge yet — open a chat once and try again.';

  @override
  String get transferBadPassword =>
      'Wrong password, or the archive was edited.';

  @override
  String get transferTruncated =>
      'The archive is incomplete — the copy did not finish.';

  @override
  String get transferNotAnArchive => 'That file is not an xVeil archive.';

  @override
  String get transferUnsupportedVersion =>
      'This xVeil archive uses an unsupported format version.';

  @override
  String get transferCorrupt => 'The archive is damaged.';

  @override
  String get settingsTransferHint =>
      'Move everything to another device through a file';

  @override
  String get transferTooLarge =>
      'The archive describes a record far larger than xVeil ever writes, so it was not read.';

  @override
  String get cloudFolderShareRevokeFailed =>
      'Could not revoke the link — it may still work. Try again.';

  @override
  String get callVideoPausedForAudioTitle => 'Video paused for audio';

  @override
  String get callVideoPausedForAudioBody =>
      'Video transmission will resume automatically when audio is stable. Your camera or screen sharing stays on.';

  @override
  String get callWeakLinkTitle => 'Weak connection';

  @override
  String get callWeakLinkBodyLocal =>
      'Your video is not getting through. Turning it off should steady the audio.';

  @override
  String get callWeakLinkBodyPeer =>
      'Your contact\'s connection cannot carry video. Turning yours off should steady the audio.';

  @override
  String get callWeakLinkTurnOffVideo => 'Turn off video';

  @override
  String get callWeakLinkAskPeer => 'Ask them too';

  @override
  String get callWeakLinkDismiss => 'Keep video';

  @override
  String get callWeakLinkAsked => 'Asked your contact to send audio only';

  @override
  String get clearRequestsTitle => 'Requests to clear';

  @override
  String get clearRequestsHint =>
      'Chats set to ask you before clearing collect their requests here. Nothing has been erased, and the other person is not told either way.';

  @override
  String get clearRequestsEmpty => 'Nobody has asked to clear a chat';

  @override
  String clearRequestsFrom(String who) {
    return '$who asked to clear your chat';
  }

  @override
  String get clearRequestsBody =>
      'Erasing removes every message of that chat from this device and your other devices. It cannot be undone.';

  @override
  String get clearRequestsKeep => 'Keep';

  @override
  String get clearRequestsErase => 'Erase';

  @override
  String get clearRequestsConfirmTitle => 'Erase this chat\'s messages?';

  @override
  String get clearRequestsConfirmBody =>
      'Every message of that chat is erased here and on your other devices. It cannot be undone.';

  @override
  String get chatMenuClearPolicy => 'Who may clear this chat at me';

  @override
  String get clearPolicyAnyone => 'Anyone in the chat';

  @override
  String get clearPolicyAdmins => 'Only an administrator';

  @override
  String get clearPolicyAsk => 'Ask me each time';

  @override
  String get clearPolicyNever => 'Nobody';

  @override
  String get clearPolicyHint =>
      'Clearing history is a request, and this is your answer to it. Your own clear always applies here and on your other devices, whatever you choose. A 1:1 chat has no administrators, so \"only an administrator\" refuses.';

  @override
  String get clearRequestsNotificationTitle => 'Somebody asked to clear a chat';

  @override
  String clearRequestsNotificationBody(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          '$count chats are waiting for your answer. Nothing has been erased.',
      one: 'One chat is waiting for your answer. Nothing has been erased.',
    );
    return '$_temp0';
  }

  @override
  String get groupRemoveMine => 'Remove my messages';

  @override
  String get groupRemoveMineConfirmTitle =>
      'Remove your messages from this device?';

  @override
  String get groupRemoveMineConfirmBody =>
      'Every message you wrote in this group is erased on this device. Other members keep their copies unless they choose otherwise. It cannot be undone.';

  @override
  String get groupRemoveMineConfirm => 'Remove';

  @override
  String get groupRemoveMineAskTitle => 'Ask the others to erase them too?';

  @override
  String get groupRemoveMineAskBody =>
      'Each member\'s app answers by its owner\'s own setting: it may erase at once, ask its owner, or refuse. You are not told which.';

  @override
  String get groupRemoveMineAskNo => 'Don\'t ask';

  @override
  String get groupRemoveMineAskYes => 'Ask';

  @override
  String get groupEraseShared => 'Erase messages for everyone';

  @override
  String get groupEraseSharedConfirmTitle => 'Erase this group\'s messages?';

  @override
  String get groupEraseSharedConfirmBody =>
      'Every message in this group is erased on this device, and every member is asked to erase the same. Each member\'s app answers by its owner\'s own setting, and you are not told which. It cannot be undone.';

  @override
  String get groupEraseSharedConfirm => 'Erase';

  @override
  String get groupClearPolicy => 'Who may erase this group\'s messages at me';

  @override
  String get groupClearPolicyHint =>
      'Erasing is a request, and this is your answer to it. What you erase yourself is erased here whatever you choose. \"Administrators only\" means the group\'s owner and administrators.';

  @override
  String clearRequestsGroupOwn(String who) {
    return '$who asks to erase their own messages in a group';
  }

  @override
  String clearRequestsGroupAll(String who) {
    return '$who asks to erase a group\'s messages';
  }

  @override
  String get clearRequestsGroupBody =>
      'Erasing removes those messages from this device. It cannot be undone.';

  @override
  String get clearRequestsGroupOwnConfirmTitle =>
      'Erase this member\'s messages in the group?';

  @override
  String get clearRequestsGroupAllConfirmTitle =>
      'Erase this group\'s messages?';

  @override
  String get quickUnlockTitle => 'Quick unlock';

  @override
  String get hideOnFocusLoss => 'Hide content when the window loses focus';

  @override
  String get hideOnFocusLossHint =>
      'If off, content may remain visible when switching apps. Password locking is configured separately.';

  @override
  String get hideOnFocusLossError =>
      'Could not save the window privacy setting.';

  @override
  String get macCaptureLimit =>
      'On macOS, window protection may not prevent capture in full-screen recordings.';

  @override
  String get protectedScreenCaptureTitle =>
      'Block screenshots and recordings on protected screens';

  @override
  String get protectedScreenCaptureWarning =>
      'This applies to the whole app profile. Recovery codes, passwords as you enter them, and other sensitive information could appear in screenshots, recordings, or screen sharing.';

  @override
  String get protectedScreenCaptureAllow => 'Allow capture';

  @override
  String get protectedScreenCaptureSaveFailed =>
      'Could not save the screen capture setting. Try again.';

  @override
  String get quickUnlockMenuHint => 'Pattern and device authentication';

  @override
  String get quickUnlockHint =>
      'Choose methods for screen unlock. To also open the container after restart, enable the option below. Your normal password remains available. These choices stay on this device.';

  @override
  String get quickUnlockPattern => 'Pattern';

  @override
  String get quickUnlockDraw =>
      'Select at least 4 distinct dots, in order. Draw or tap. Leave both grids empty to keep the existing pattern.';

  @override
  String get quickUnlockRepeat => 'Repeat the sequence';

  @override
  String get quickUnlockReset => 'Clear both grids';

  @override
  String get quickUnlockMismatch => 'The sequences do not match.';

  @override
  String get quickUnlockSystem => 'Device authentication';

  @override
  String get quickUnlockSystemHint =>
      'Fingerprint or face recognition supported by your OS. Windows Hello may also offer a device PIN. No biometric data is stored in xVeil.';

  @override
  String get quickUnlockUnavailable =>
      'Device authentication is unavailable or no biometrics are enrolled.';

  @override
  String get quickUnlockReason => 'Unlock the xVeil screen';

  @override
  String get quickUnlockSaveFailed =>
      'Could not save. Check the password, matching patterns (at least 4 dots), or system authentication; try again after any attempt delay.';

  @override
  String get quickUnlockWithPattern => 'Unlock with pattern';

  @override
  String get nicknameUsageHint =>
      'Share @name with a contact: they can enter it in Add contact. The name belongs to your identity; the node ID remains unchanged.';

  @override
  String get avatarChoose => 'Choose photo';

  @override
  String get avatarRemove => 'Remove photo';

  @override
  String get avatarSharingHint =>
      'Your photo is shared with accepted contacts and linked devices. The original filename and photo metadata are removed.';

  @override
  String get avatarFailed =>
      'Could not save the photo. Choose an image up to 8 MiB and try again.';

  @override
  String get startupUnlockTitle => 'Also unlock after restart';

  @override
  String get startupUnlockBiometricOnlyHint =>
      'Without re-entering the pattern, sign-in after a restart will use biometrics only. Your existing screen-lock pattern stays available.';

  @override
  String get startupUnlockHint =>
      'Saves this sign-in in the OS secure store on this device. This leaves evidence that quick sign-in is configured, even while the hidden container is locked. It replaces the previously saved sign-in for this app profile. Keep your password: OS reset or biometric changes can make quick sign-in unavailable.';

  @override
  String get startupUnlockFailed =>
      'Could not unlock. Check the pattern or system confirmation; wait before retrying after repeated failures. You can always enter the container password.';

  @override
  String get startupUnlockBiometricFailed =>
      'Biometric sign-in requires a saved sign-in method. Enter your password and check the after-restart option and biometrics in Quick unlock settings.';

  @override
  String get wipeLeftQuickUnlock =>
      'saved quick sign-in in the OS secure store (removal could not be verified)';

  @override
  String get startupUnlockConsentSaveFailed =>
      'Screen lock settings were saved. xVeil could not save your choice to allow sign-in after restart.';

  @override
  String get startupUnlockConsentRemoveFailed =>
      'Screen lock settings were saved and the OS entry was removed. xVeil could not save the updated sign-in preference.';

  @override
  String get startupUnlockSaveFailed =>
      'Screen lock settings were saved. Could not set up sign-in after restart in the system credential store. Unlock the device, then try saving again. Your container password still works.';

  @override
  String get startupUnlockDisableFailed =>
      'Screen lock settings were saved. Could not confirm removal of quick sign-in after restart from OS storage.';

  @override
  String get startupUnlockReview =>
      'Quick sign-in after restart could not be confirmed. To set it up again, choose a sign-in method, enter your password, and save. To turn it off, switch it off and save.';

  @override
  String get chatFileSavePermissionDenied =>
      'No permission to write to this location. Choose another folder or allow access in the system file picker.';

  @override
  String get chatFileSavedToChosenFolder =>
      'File saved to the location you chose';

  @override
  String get chatFileDownloadedInApp =>
      'Downloaded to the app folder. Use “Save as” to choose a folder in Files.';

  @override
  String get chatFileSaveAs => 'Save as';

  @override
  String get callLockScreenTitle => 'Calls on the lock screen';

  @override
  String get callLockScreenAllowed =>
      'Full-screen calls allowed. Keep the node running in the background to receive calls when the app is closed.';

  @override
  String get callLockScreenPermissionHint =>
      'Full-screen calls are disabled in Android settings.';

  @override
  String get callLockScreenPermissionUnknown =>
      'xVeil could not check full-screen call permission.';

  @override
  String get callLockScreenSettingsFailed =>
      'Could not open Android call notification settings.';

  @override
  String get callAlertSettingsTitle => 'Incoming call notifications';

  @override
  String get callAlertSettingsEnabled =>
      'Android allows incoming call notifications.';

  @override
  String get callAlertSettingsAppBlocked =>
      'Android notifications for xVeil are off.';

  @override
  String get callAlertSettingsChannelBlocked =>
      'The Android notification channel for incoming calls is off.';

  @override
  String get callAlertSettingsChannelReduced =>
      'Android has lowered the importance of incoming call notifications. Full-screen calls need high importance.';

  @override
  String get callAlertSettingsUnknown =>
      'xVeil could not check incoming call notifications in Android settings.';

  @override
  String get inviteShareTab => 'Share';

  @override
  String get inviteAddTab => 'Add';

  @override
  String get inviteShowLink => 'Show contact link';

  @override
  String get inviteNotReady =>
      'Your contact QR will appear when the node is ready. You can add someone in the Add tab.';

  @override
  String get callNoiseSuppression => 'Microphone noise suppression';

  @override
  String get callNoiseSuppressionHint =>
      'Reduce background noise in your microphone. Echo cancellation stays on.';

  @override
  String get callNoiseSuppressionFailed =>
      'Could not change noise suppression.';

  @override
  String get onboardRecoveryCertificateDetails => 'View recovery certificate';

  @override
  String get onboardRecoveryCodeOnlyNow => 'This code is shown only now.';

  @override
  String get quickUnlockMethods => 'Unlock methods';

  @override
  String get startupUnlockBrief =>
      'Stores an unlock credential in the OS. Quick access will be discoverable.';

  @override
  String get storageHiddenBrief => 'Encrypted hidden space';

  @override
  String get storagePlainBrief => 'Data presence is visible on this device';

  @override
  String get storageCompactBrief =>
      'Requires every identity’s password. Other identities will be deleted.';

  @override
  String get storageAutoCompactBrief =>
      'Keeps only the current identity. Enable only when it is the sole identity here.';

  @override
  String get storagePaddingBrief =>
      'Uses less space; weaker size disguise. Takes effect after reopening.';

  @override
  String get seedsSwitchOnBrief =>
      'Discovery is on. The directory learns your network address.';

  @override
  String get seedsSwitchOffBrief => 'Discovery is off. Add a node manually.';

  @override
  String get onboardRecoveryWhy => 'Why keep the certificate';

  @override
  String get nodeConnectTitle => 'Connect by QR';

  @override
  String get nodeConnectHint =>
      'Run veil-connect on the server, then scan its temporary QR. Keep the terminal open.';

  @override
  String get nodeConnectLink => 'Temporary connection code';

  @override
  String get nodeConnectTrust =>
      'Connect only to your server. This QR grants control with the permissions of the account running veil-connect. It expires when the helper closes.';

  @override
  String get nodeConnectAction => 'Connect';

  @override
  String get nodeConnectTemporary => 'Temporary HTTPS access';

  @override
  String get nodeConnectExpired =>
      'Access expired. Run veil-connect again and scan the new QR.';

  @override
  String get nodeConnectError =>
      'Could not connect. Check the code, server address, port and certificate.';

  @override
  String get nodeConnectRefresh => 'Renew QR access';

  @override
  String get folderSyncSavedTitle => 'Saved copies';

  @override
  String get folderSyncSavedHint =>
      'Save as creates a separate file. An incoming copy may be incomplete if the transfer was interrupted.';

  @override
  String get folderSyncSavedPrevious => 'Previous version';

  @override
  String get folderSyncSavedIncoming => 'Incoming copy';

  @override
  String get folderSyncSavedUnknown => 'Copy without a recorded filename';

  @override
  String get folderSyncSavedUnreadable => 'Cannot read this copy';

  @override
  String get folderSyncSavedEmpty => 'No saved copies yet.';

  @override
  String get folderSyncSavedLoadFailed =>
      'Could not read saved copies. The folder may be busy; try refreshing the list.';

  @override
  String get folderSyncSavedChanged =>
      'The copy changed while it was being read. Refresh the list and try saving again.';

  @override
  String get folderSyncSavedSessionChanged =>
      'The identity changed or was locked. Open this list again.';

  @override
  String get folderSyncSavedRefresh => 'Refresh list';

  @override
  String get folderSyncSavedNext => 'Next page';

  @override
  String get folderSyncSavedRemove => 'Remove saved copy';

  @override
  String get folderSyncSavedRemoveConfirm =>
      'This permanently removes the selected copy. Save it elsewhere first if you need it. The current synced file is kept. Copies still needed for recovery cannot be removed.';

  @override
  String get folderSyncSavedRemoved => 'Saved copy removed';

  @override
  String get folderSyncSavedRemoveFailed =>
      'Could not remove this copy. It may still be needed for recovery. Refresh the list or save it elsewhere.';

  @override
  String get storageEncryptedTitle => 'Encrypted storage';

  @override
  String get storageEncryptedBrief =>
      'Separate encrypted storage for each identity.';

  @override
  String get storageEncryptedBody =>
      'The number of identities is visible. Space is reclaimed for this identity without touching hidden spaces.';

  @override
  String get storageChooseIdentity => 'Choose an identity';

  @override
  String get storageSelectionFailed =>
      'Could not change storage. Please try again.';

  @override
  String get storageOpenPlain => 'Open unencrypted storage';

  @override
  String get storageOwnedCleanup =>
      'Space is reclaimed automatically for this identity.';

  @override
  String get storageUnencryptedTitle => 'Unencrypted storage';

  @override
  String get storageUnencryptedBrief =>
      'Files on this device are not protected by a password.';

  @override
  String get storageUnencryptedWarning =>
      'Anyone who can read this app’s files can read your messages, files and identity keys. Use this only on a trusted device.';

  @override
  String get storagePlainMasterWarning =>
      'This unencrypted master will store the keys of every linked identity without encryption.';

  @override
  String get storageNewIdentityMode => 'New identity storage';

  @override
  String get storageNewMasterMode => 'Space storage';

  @override
  String get identityEraseRecoveryTitle => 'Identity deletion is unfinished';

  @override
  String get identityEraseRecoveryBody =>
      'Retry to finish the operation. Identities stay offline until it is complete.';

  @override
  String get identityEraseRecoveryHint =>
      'If it still fails, save an error report.';

  @override
  String get identityEraseRecoveryLock => 'Lock';

  @override
  String get identityEraseRecoveryFailed =>
      'Could not finish deletion. You can try again.';

  @override
  String get identityEraseReview => 'Review other files';

  @override
  String get identityEraseReviewTitle =>
      'Other files in this identity’s folder';

  @override
  String identityEraseReviewSummary(int files, int directories, int bytes) {
    return 'Files: $files. Folders: $directories. Size: $bytes bytes.';
  }

  @override
  String get identityEraseReviewWarning =>
      'These files are not recognized by xVeil. Delete them with this identity? This cannot be undone. Other identities will not be deleted.';

  @override
  String get identityEraseReviewConfirm => 'Delete everything in this identity';

  @override
  String get decoyStorageTitle => 'Sign-in and storage';

  @override
  String get decoyStorageHint =>
      'To use this password, choose Hidden space on the sign-in screen. Encrypted and unencrypted identities remain listed in the public catalog. An unencrypted master exposes the keys of every identity linked to it.';

  @override
  String get identitySetupRecoveryTitle => 'Setup was not completed';

  @override
  String get identitySetupRecoveryBlank =>
      'This space has no identity yet. You can create one here using the usual recovery certificate steps.';

  @override
  String get identitySetupRecoveryPending =>
      'Setup stopped after writing data. xVeil will not start an identity or replace those records. Save a report and return to sign-in.';

  @override
  String get identitySetupRecoveryCreate => 'Create an identity in this space';

  @override
  String get identitySetupRecoveryMasterTitle => 'Were you creating a master?';

  @override
  String get identitySetupRecoveryMasterBody =>
      'If you were creating a duress master, return to your original master and repeat that operation with the same password. Do not create an ordinary identity here instead.';

  @override
  String get identitySetupReplayBody =>
      'Finish setting up this identity from the saved data.';

  @override
  String get identitySetupReplayAction => 'Finish setup';

  @override
  String get identitySetupReplayError =>
      'Setup could not finish. Check the password; save a report if the error repeats.';

  @override
  String get storageOwnedReclaim => 'Reclaim space';

  @override
  String get storageOwnedReclaimHelp =>
      'Repack this identity’s storage while preserving its messages, files and keys. Space is normally reclaimed automatically.';

  @override
  String get profileErasurePendingTitle => 'Storage erasure is not finished';

  @override
  String get profileErasurePendingBody =>
      'Some data may already have been deleted. Normal sign-in is temporarily blocked to avoid replacing data while erasure is unfinished.';

  @override
  String get compactOfferVisibleHint =>
      'These separate stores keep their data. Unlock each to update links to hidden identities.';

  @override
  String get compactOfferApprovePlaintext => 'Allow link updates';

  @override
  String get compactOfferOutcomeUncertain =>
      'The container may already have changed. Do not repeat compaction. Reopen the app to check your identities.';

  @override
  String get masterSetupReplayBody =>
      'Finish creating the master and its new identity from the saved plan. Existing identities will be kept.';

  @override
  String get masterSetupReplayPassword => 'Master password';

  @override
  String get masterSetupReplayChildPassword => 'Password for the new identity';

  @override
  String get masterAppendReplayBody =>
      'Continue adding the new identity. Your existing data will be kept.';

  @override
  String get storageAclPotentialGrants =>
      'The ACL lists these grants. Deny rules and group membership can limit actual access.';

  @override
  String get storageAclSettingsReadOnly =>
      'xVeil can read these settings. It can save changes after the file is owned by your account and other accounts lack write access.';

  @override
  String get storageAclUnlockReadRisk =>
      'Other accounts may be able to read this storage. Check the accounts and rights before deciding whether to continue.';

  @override
  String get folderSyncConfirmRoot => 'Confirm sync folder';

  @override
  String folderSyncConfirmExistingRoot(String path) {
    return 'Confirm that $path is the folder belonging to this sync pair. Existing sync history and deletion settings will apply.';
  }

  @override
  String folderSyncWindowsRootRedirectable(String path) {
    return 'Windows permissions may let another account redirect $path. Choose a folder whose path other accounts cannot redirect, or ask your administrator to review its permissions.';
  }

  @override
  String get mediaCameraPermissionDenied =>
      'Camera access was denied. Allow xVeil to use the camera in your system privacy settings and try again.';

  @override
  String get mediaMicrophonePermissionDenied =>
      'Microphone access was denied. Allow xVeil to use the microphone in your system privacy settings and try again.';

  @override
  String get mediaPermissionCheckUnavailable =>
      'Could not check device access. Open your system privacy settings or try again.';

  @override
  String get mediaScreenPermissionDeclined =>
      'Screen-sharing permission was declined or the request was closed. Start sharing again and confirm the system prompt.';

  @override
  String get mediaScreenStartFailed =>
      'Screen sharing could not start. Try again after closing any other screen capture.';

  @override
  String get mediaScreenStopUnconfirmed =>
      'Could not confirm that screen sharing stopped. Try again.';

  @override
  String get notificationPermissionDenied =>
      'System notifications are disabled for xVeil. You can enable them in system settings.';

  @override
  String get devicesPairLanDenied =>
      'The system denied access to the local network. Check the local-network or firewall settings for xVeil, or use the other linking method below.';

  @override
  String get quickUnlockAuthCancelled =>
      'System authentication was cancelled. Try again or use your password.';

  @override
  String get quickUnlockAuthNotEnrolled =>
      'Set up biometrics or device sign-in in your system settings, then try again.';

  @override
  String get quickUnlockAuthLockedOut =>
      'System authentication is locked. Use your password and unlock biometrics in system settings.';

  @override
  String get quickUnlockAuthFailed =>
      'The system could not authenticate you. Check the device sign-in settings or use your password.';

  @override
  String get storageAclMaintenanceBlocked =>
      'This operation would replace a file whose access settings xVeil cannot preserve. Review the access settings before retrying.';

  @override
  String get storageAclRetryOperation =>
      'Choice saved. Retry the operation when you are ready.';

  @override
  String get storageAclReview => 'Review access permissions';

  @override
  String get startupRuntimeAccessDenied =>
      'The operating system denied access to the folder used for connection control. Check your account’s permissions or choose another folder.';

  @override
  String get plainDownloadExistingDestination =>
      'A file already exists there. Pick a different name to keep that file.';

  @override
  String get exportAccessPolicyCannotBePreserved =>
      'Could not preserve the existing file’s permissions. The existing file was kept. Choose a different name.';

  @override
  String get exportDestinationChanged =>
      'The destination changed while saving. Check the folder and choose a file name again.';

  @override
  String get exportDestinationNotFile =>
      'The selected path points to a directory or another object. Choose a regular file name.';

  @override
  String get exportPartialMayRemain =>
      'An incomplete file may remain in the selected location.';

  @override
  String get folderSyncPropagateDeletions => 'Sync deletions';

  @override
  String get folderSyncPropagateDeletionsHelp =>
      'Deletions are paused while other accounts can modify the folder.';

  @override
  String get folderSyncAclTraversalRisk =>
      'Other accounts can traverse this folder. They may access items by name if the item’s own permissions allow it.';

  @override
  String get storageAclInheritedGrants =>
      'Permissions that may be inherited by items inside this folder';

  @override
  String get startupUnlockVaultCancelled =>
      'System authentication was cancelled. Save again to set up sign-in after restart.';

  @override
  String get startupUnlockVaultNotEnrolled =>
      'The credential store requires an enrolled biometric. Set up fingerprint or face recognition in system settings and save again.';

  @override
  String get startupUnlockVaultLockedOut =>
      'The system temporarily blocked biometric authentication. Unlock your device with its passcode and try saving again.';

  @override
  String get startupUnlockVaultProtectionChanged =>
      'The system invalidated the saved sign-in key. Review your biometric setup in system settings and save again with the container password.';

  @override
  String get startupUnlockVaultUnavailable =>
      'The system credential store or biometric authentication is unavailable. Check your device and security settings before saving again.';

  @override
  String get networkBackgroundRequestUnavailable =>
      'Android could not open the battery exemption request. You can check this permission in system settings.';

  @override
  String get mediaPermissionRestricted =>
      'A system restriction blocks access to the microphone or camera.';

  @override
  String get transferArchivePickFailed =>
      'Could not select an archive. Try choosing the file again.';

  @override
  String transferArchiveReadFailed(String path, String reason) {
    return 'Could not read the archive at $path. $reason';
  }

  @override
  String get plainDownloadChooseDestinationAgain =>
      'The app could not verify the original download file. Choose a save location again.';

  @override
  String get profileAclAllowSession => 'Allow until restart';

  @override
  String get profileEraseExtraFiles =>
      'These additional files will be deleted with this profile if you approve and retry. Deletion cannot be undone.';

  @override
  String get notificationPermissionPolicy =>
      'System policy blocks xVeil notifications. Ask the administrator who manages this device.';

  @override
  String get notificationPermissionManifest =>
      'This installation cannot post system notifications.';

  @override
  String get notificationPermissionUnknown =>
      'xVeil could not check the system notification setting. Check your device’s notification settings.';

  @override
  String get networkBackgroundPermissionUnknown =>
      'xVeil could not check the system battery exemption.';

  @override
  String get networkBackgroundPermissionGranted =>
      'Android battery optimisation is disabled for xVeil.';

  @override
  String get networkBackgroundServiceInactive =>
      'Background operation is enabled, but the service or CPU wake lock is not active. Transfers may slow down when the screen is off.';

  @override
  String get networkBackgroundSystemRestricted =>
      'Android may restrict background transfer speed (battery optimization or power saving).';

  @override
  String get networkBackgroundServiceUnknown =>
      'Could not verify the actual background service state.';

  @override
  String get networkBackgroundServiceChangeFailed =>
      'Could not change the background service state. The switch shows the option you selected.';

  @override
  String get networkBackgroundPreferenceNotSaved =>
      'Could not save your background setting. Your current choice may revert the next time the app starts.';

  @override
  String get networkBackgroundSettingsUnavailable =>
      'Android could not open the system settings for xVeil.';

  @override
  String get exportDirectoryAccessRisk =>
      'Other accounts can change entries in this folder. They may be able to move or remove the exported file.';

  @override
  String downloadDestinationAccessDenied(String path) {
    return 'The system denied access to the download destination $path. The download is paused. Check the permissions or choose a different destination.';
  }

  @override
  String sendSourceAccessDenied(String path) {
    return 'The system denied read access to $path.';
  }

  @override
  String get mediaPermissionStatusUnavailable =>
      'The app could not determine whether the system allows microphone or camera access.';

  @override
  String get storageAclInheritedFilesAndFolders => 'files and folders';

  @override
  String get storageAclInheritedFiles => 'files';

  @override
  String get storageAclInheritedFolders => 'folders';

  @override
  String get storageAclDirectChildrenOnly => 'direct children only';

  @override
  String get trustedDeviceTitle => 'Trusted device';

  @override
  String get trustedDeviceDescription =>
      'Renew this identity’s device credential automatically, without entering the recovery secret again.';

  @override
  String get trustedDeviceRisk =>
      'The recovery secret will be encrypted and its encryption key kept in this computer or phone’s secure system vault. Anyone who gains control of this device and its unlocked identity may be able to recover the identity. Enable only on a device you trust.';

  @override
  String get trustedDeviceEnable => 'Trust this device';

  @override
  String get trustedDeviceDisable => 'Forget device trust';

  @override
  String get trustedDeviceEnabled =>
      'This device can renew its credential automatically.';

  @override
  String get trustedDeviceOff =>
      'The recovery secret will be requested when renewal is needed.';

  @override
  String get trustedDeviceUnavailable =>
      'The saved trust could not be verified or removed. You can forget it or set it up again.';

  @override
  String get trustedDeviceSetupFailed =>
      'Could not save trusted-device access. Your identity is still available; you can configure trust in My devices.';

  @override
  String get trustedDeviceForgetFailed =>
      'Could not confirm removal of the trusted-device key. Automatic renewal is disabled for this session. Retry in My devices.';

  @override
  String get trustedDeviceForgotten => 'Trusted-device access removed.';

  @override
  String get trustedDeviceRenewed => 'Device credential renewed automatically.';

  @override
  String get transferExportSectionsSkipped =>
      'The archive may be incomplete: some group or cloud data was unavailable or exceeded the archive limits.';

  @override
  String get transferEstimateIncomplete =>
      'Some group or cloud data could not be counted. The estimate is partial; export will try to read it again.';

  @override
  String get transferEstimateUnknown =>
      'Size has not been counted. Export can still be attempted.';

  @override
  String get transferRetryEstimate => 'Retry size estimate';

  @override
  String get recoveryProtectionLabel => 'Recovery certificate protection';

  @override
  String get recoveryProtectionCode =>
      'Separate random recovery code (recommended)';

  @override
  String get recoveryProtectionPassword => 'My own password';

  @override
  String get recoveryProtectionFile => 'File only — no password';

  @override
  String get recoveryPasswordHint =>
      'Use a long, unique password (at least 12 characters). Argon2id makes each guess expensive, but a weak password can still be guessed offline.';

  @override
  String get recoveryPasswordConfirm => 'Repeat the certificate password';

  @override
  String get recoveryFileOnlyRisk =>
      'Anyone who obtains this file can take control of this identity. Keep it in a trusted location or encrypted storage.';

  @override
  String get recoveryFileOnlyAccept =>
      'I understand that the file alone grants access to my identity.';

  @override
  String get recoveryReissueWarning =>
      'Reissuing the certificate does not revoke previous copies. An old certificate and its secret still recover the same identity.';

  @override
  String get recoveryApplyProtection => 'Apply protection';

  @override
  String get recoveryPasswordLabel => 'Certificate password';

  @override
  String get recoveryPasswordSaved =>
      'Keep this password separately from the certificate. It cannot be reset.';

  @override
  String get recoveryFileOnlySaved =>
      'This file alone is sufficient to recover the identity.';

  @override
  String get recoveryArchiveFileOnly =>
      'The archive includes a file-only recovery credential. Keep the archive protected.';

  @override
  String get mediaMusicArtist => 'Artist';

  @override
  String get mediaMusicAlbum => 'Album';

  @override
  String get mediaMusicGenre => 'Genre';

  @override
  String get mediaMusicIndexTags => 'Read tags from available music';

  @override
  String get mediaMusicAllTracks => 'All tracks';

  @override
  String mediaMusicTagged(int tagged, int total) {
    return 'Music tags: $tagged of $total tracks. Only files already on this device were read.';
  }

  @override
  String get mediaMusicTagLimit =>
      'The music tag index is full. Playback and playlists remain available.';

  @override
  String get mediaMinimizeMusic => 'Minimize player';

  @override
  String get mediaExpandMusic => 'Open player';

  @override
  String get mediaCloseMusic => 'Stop and close player';

  @override
  String get mediaPause => 'Pause';

  @override
  String get mediaEmbeddedSubtitles => 'Embedded subtitles';

  @override
  String get mediaBackgroundMusic => 'Continue music in background';

  @override
  String get mediaBackgroundMusicBody =>
      'If the OS permits, music keeps playing when you minimize the app or turn off the screen. Locking or changing the xVeil identity always stops it.';

  @override
  String get rendezvousTitle => 'Network name and meeting-point key';

  @override
  String get rendezvousName => 'Network name';

  @override
  String get rendezvousNameHint => 'Empty uses this build’s network.';

  @override
  String get rendezvousKey => 'Meeting-point key';

  @override
  String get rendezvousKeyHint => 'Empty uses the common point for this name.';

  @override
  String get rendezvousKeyEmpty => 'Key: empty';

  @override
  String get rendezvousKeySet => 'Key: set';

  @override
  String get rendezvousExplain =>
      'The name and optional key select public BitTorrent DHT and Nostr meeting points. They do not authorize access or separate an already connected network. Known nodes and other enabled discovery methods remain available.';

  @override
  String get rendezvousInvalidName =>
      'Use 1–64 lowercase Latin letters, digits or hyphens; start with a letter, no trailing hyphen. Reserved names must match this build.';

  @override
  String get rendezvousInvalidKey => 'The key must fit in 256 UTF-8 bytes.';

  @override
  String get rendezvousSaveFailed =>
      'Could not save the meeting-point settings.';

  @override
  String get rendezvousReadFailed =>
      'Could not read the saved meeting point. Public discovery is not enabled on a guess.';

  @override
  String get identityRestoreAction => 'Restore';

  @override
  String get identityRestoreTitle => 'Restore this identity';

  @override
  String get identityRestoreBody =>
      'This identity holds a recovery certificate but no key material, so its node will not start under an address anyone knows. Choose the certificate and enter its recovery code; the identity comes back at the same address.';

  @override
  String get identityRestoreFailed =>
      'The certificate or its code did not open this identity.';
}
