/// Match the native EMFILE description even when wrapped in a VeilException.
bool isNodeFileLimitError(String? message) =>
    message?.toLowerCase().contains('too many open files') == true ||
    message?.contains('(os error 24)') == true;
