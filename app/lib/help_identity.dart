typedef HelpRequestIdentity = ({
  String requestId,
  String bookId,
  String packageVersion,
  String manifestFingerprint,
  int cutoffMs,
});

/// The player captures this identity before handing work to speech or HTTP.
typedef HelpAttempt = ({String playerSessionId, HelpRequestIdentity request});

bool acceptsHelpResponse({
  required HelpAttempt? active,
  required HelpAttempt started,
  required HelpRequestIdentity echoed,
}) => active == started && started.request == echoed;
