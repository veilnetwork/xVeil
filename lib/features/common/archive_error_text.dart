import 'dart:io';

import '../../domain/data_transfer.dart';
import '../../l10n/app_localizations.dart';

String archiveFailureText(AppL10n l, TransferFailure failure) =>
    switch (failure) {
      TransferFailure.notAnArchive => l.transferNotAnArchive,
      TransferFailure.unsupportedVersion => l.transferUnsupportedVersion,
      TransferFailure.badPassword => l.transferBadPassword,
      TransferFailure.truncated => l.transferTruncated,
      TransferFailure.corrupt => l.transferCorrupt,
      TransferFailure.recordTooLarge => l.transferTooLarge,
    };

String archiveReadFailureText(
  AppL10n l,
  FileSystemException error, {
  String? path,
}) => l.transferArchiveReadFailed(
  path ?? error.path ?? '',
  error.osError?.message ?? error.message,
);
