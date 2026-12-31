// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appName => 'Fluctio';

  @override
  String get navChat => 'Chat';

  @override
  String get navKnowledge => 'Knowledge';

  @override
  String get navWiki => 'Wiki';

  @override
  String get navResearch => 'Research';

  @override
  String get researchNewPlaceholder => 'Enter a question to research…';

  @override
  String get researchCreate => 'Research';

  @override
  String get researchEmpty => 'No research yet';

  @override
  String researchNodesCount(int n) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other: '$n nodes',
      one: '1 node',
    );
    return '$_temp0';
  }

  @override
  String get researchNotFound => 'Research not found or deleted';

  @override
  String get researchNodeRunning => 'Searching and reasoning…';

  @override
  String researchSourcesCount(int n) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other: '$n sources',
      one: '1 source',
    );
    return '$_temp0';
  }

  @override
  String researchDomainsCount(int n) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other: '$n domains',
      one: '1 domain',
    );
    return '$_temp0';
  }

  @override
  String researchChildrenCount(int n) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other: '$n follow-ups',
      one: '1 follow-up',
    );
    return '$_temp0';
  }

  @override
  String get researchPrevLevel => 'Up one level';

  @override
  String get researchNextLevel => 'Next level';

  @override
  String get researchTopLevel => 'Top level';

  @override
  String get researchNoNextLevel => 'No follow-ups';

  @override
  String get researchNoChildren => 'No follow-ups yet';

  @override
  String get researchFollowUpPlaceholder => 'Ask a follow-up on this node…';

  @override
  String get researchListError => 'Failed to load';

  @override
  String get researchStop => 'Stop';

  @override
  String get researchRetry => 'Retry';

  @override
  String get researchCompose => 'Organize & save';

  @override
  String get researchComposeCheck => 'Select this node for organize-and-save';

  @override
  String get researchComposeTitle =>
      'Organize research into the knowledge base';

  @override
  String researchComposeDesc(int n) {
    return '$n node(s) selected. The model organizes them along the question threads and writes the result through its KB tools (a new note by default).';
  }

  @override
  String get researchComposeInstructionPh =>
      'Optional instruction: append to an existing note / extract todos / conclusions only…';

  @override
  String get researchComposeRun => 'Organize';

  @override
  String get researchComposeRunning =>
      'Organizing and writing to the knowledge base…';

  @override
  String get researchComposeDone => 'Organized';

  @override
  String researchComposeDoneDesc(int n) {
    return '$n selected node(s) processed. The model reported:';
  }

  @override
  String get researchComposeFailed => 'Organize request failed';

  @override
  String get researchDeleteConfirm => 'Delete this research and all its nodes?';

  @override
  String get researchSourcesTitle => 'Sources';

  @override
  String get researchViewCanvas => 'Canvas view';

  @override
  String get researchViewOutline => 'Outline view';

  @override
  String get researchCanvasZoomOut => 'Zoom out';

  @override
  String get researchCanvasZoomIn => 'Zoom in';

  @override
  String get researchCanvasReset => 'Reset view';

  @override
  String get researchSpawn => 'Expand follow-up';

  @override
  String get researchDetail => 'Details';

  @override
  String get navTools => 'Tools';

  @override
  String get navSettings => 'Settings';

  @override
  String get comingSoon => 'This module arrives in a later milestone';

  @override
  String get setupTitle => 'Connect to your Fluctio';

  @override
  String get serverAddress => 'Server address';

  @override
  String get serverAddressHint => 'https://your-domain.com';

  @override
  String get allowSelfSigned => 'Trust self-signed certificates';

  @override
  String get allowSelfSignedSub => 'For LAN / self-hosted test addresses only';

  @override
  String get testConnection => 'Test connection';

  @override
  String get testing => 'Testing…';

  @override
  String get connectionOk => 'Connected';

  @override
  String get connectionFailed => 'Could not reach this address';

  @override
  String get saveAndContinue => 'Save and continue';

  @override
  String get loginTitle => 'Sign in';

  @override
  String get currentServer => 'Server';

  @override
  String get changeServer => 'Change server';

  @override
  String get accountLabel => 'Account';

  @override
  String get passwordLabel => 'Password';

  @override
  String get signIn => 'Sign in';

  @override
  String get signingIn => 'Signing in…';

  @override
  String get errorInvalidCredentials => 'Wrong account or password';

  @override
  String get errorRateLimited => 'Too many attempts; retry in a few minutes';

  @override
  String get errorNetwork =>
      'Network error — check the address and your connection';

  @override
  String get errorServerUnavailable =>
      'Server unavailable (gateway error) — retry later or check the server';

  @override
  String get errorInvalidFormat =>
      'Invalid address — must start with https:// (or LAN http://)';

  @override
  String get errorHttpsRequired => 'Public addresses must use https';

  @override
  String get errorLanNeedsTrust =>
      'LAN http addresses need \"trust self-signed\" enabled';

  @override
  String get sectionServer => 'Server';

  @override
  String get sectionAccount => 'Account';

  @override
  String get signedInAs => 'Signed in';

  @override
  String get notSignedIn => 'Not signed in';

  @override
  String get signOut => 'Sign out';

  @override
  String get switchServer => 'Switch server';

  @override
  String get confirmSignOut => 'Sign out of the current account?';

  @override
  String get cancel => 'Cancel';

  @override
  String get chatNew => 'New chat';

  @override
  String get chatSearchHint => 'Search chats';

  @override
  String get chatNoMatch => 'No matching chats';

  @override
  String get chatSessions => 'Chats';

  @override
  String get chatTodo => 'Session todo';

  @override
  String get chatTodoEmpty => 'No todo items for this session';

  @override
  String get chatTodoClear => 'Archive and clear the checklist';

  @override
  String chatRateLimited(Object attempt) {
    return 'Model rate-limited, retrying automatically (attempt $attempt)';
  }

  @override
  String chatRetrying(Object attempt) {
    return 'Network hiccup, retrying (attempt $attempt)';
  }

  @override
  String get chatStop => 'Stop';

  @override
  String get chatStopped => 'Stopped';

  @override
  String get chatResend => 'Resend';

  @override
  String get chatRegenerate => 'Regenerate';

  @override
  String get chatReconnecting => 'Reconnecting';

  @override
  String get chatPullForLatest => 'Pull up for the latest';

  @override
  String get chatFetchingLatest => 'Fetching the latest…';

  @override
  String get chatCompacted => 'Context compacted';

  @override
  String get chatHistoryError => 'Failed to load history';

  @override
  String get chatEmpty => 'Type a message to start';

  @override
  String get chatAuthTitle => 'Approval needed';

  @override
  String get chatToolCalling => 'Tool call';

  @override
  String get chatAgentTyping => 'Agent is typing…';

  @override
  String chatAgentUsingTool(String name) {
    return 'Using $name…';
  }

  @override
  String get chatToolRunning => 'running';

  @override
  String get chatToolDone => 'done';

  @override
  String chatToolsUsed(int tools, int rounds) {
    String _temp0 = intl.Intl.pluralLogic(
      rounds,
      locale: localeName,
      other: '$rounds rounds',
      one: '1 round',
    );
    String _temp1 = intl.Intl.pluralLogic(
      rounds,
      locale: localeName,
      other: '$rounds rounds',
      one: '1 round',
    );
    String _temp2 = intl.Intl.pluralLogic(
      tools,
      locale: localeName,
      other: 'Used $tools tools across $_temp0',
      one: 'Used $tools tool across $_temp1',
    );
    return '$_temp2';
  }

  @override
  String chatToolsRunning(int done, int total, int rounds) {
    return 'Running tools… ($done/$total across $rounds rounds)';
  }

  @override
  String get chatNoAgent => 'No agents available';

  @override
  String get chatLoadAgents => 'Retry';

  @override
  String get chatNoSessions => 'No chats yet';

  @override
  String get chatRename => 'Rename';

  @override
  String get chatDelete => 'Delete';

  @override
  String get chatDeleteConfirm => 'Delete this chat? This cannot be undone';

  @override
  String get chatOnlyMode => 'Chat-only mode';

  @override
  String get chatPin => 'Pin to top';

  @override
  String get chatUnpin => 'Unpin';

  @override
  String get chatThinking => 'Thinking…';

  @override
  String get chatThinkingHint =>
      'On: the model thinks as it normally would. Off: thinking is suppressed from this message on, so simple tasks respond faster. Applies per message. Models that always think may still return thinking content even when off — that is expected.';

  @override
  String get chatSteer => 'Steer the running turn';

  @override
  String get btwTitle => 'Side question';

  @override
  String get btwInputHint => 'Ask about this conversation…';

  @override
  String get btwBusy => 'A side question is already running for this session';

  @override
  String get btwInterrupted => 'The answer was cut off before completion';

  @override
  String get chatToday => 'Today';

  @override
  String get chatYesterday => 'Yesterday';

  @override
  String get chatPickAttachmentError => 'Could not read the attachment';

  @override
  String get chatAttachLimit => 'Up to 8 attachments';

  @override
  String chatFileTooLarge(String name) {
    return 'File too large (50MB max): $name';
  }

  @override
  String get chatAttachTotalTooLarge =>
      'Attachments exceed the 100MB total cap';

  @override
  String get navProjects => 'Projects';

  @override
  String get navMe => 'Me';

  @override
  String get drawerRole => 'Your AI assistant';

  @override
  String get drawerChatHistory => 'Chat history';

  @override
  String get projectsEmpty => 'No projects yet';

  @override
  String get kbSearchHint => 'Search knowledge…';

  @override
  String get kbArticles => 'Articles';

  @override
  String get kbNotes => 'Notes';

  @override
  String get kbIdeas => 'Ideas';

  @override
  String get kbTodos => 'Todos';

  @override
  String get kbDiary => 'Diary';

  @override
  String get kbViewList => 'List';

  @override
  String get kbViewCalendar => 'Calendar';

  @override
  String get kbViewGantt => 'Gantt';

  @override
  String get kbViewMonth => 'Month';

  @override
  String get kbViewWeek => 'Week';

  @override
  String get kbViewDay => 'Day';

  @override
  String get kbScopeMonth => 'This month';

  @override
  String get kbScopeWeek => 'This week';

  @override
  String get kbScopeDay => 'Today';

  @override
  String get kbNoTodos => 'No todos';

  @override
  String kbGanttCount(int n) {
    return '$n items';
  }

  @override
  String get kbBookmarks => 'Bookmarks';

  @override
  String get kbCards => 'Cards';

  @override
  String get kbWiki => 'Wiki';

  @override
  String get diaryOverview => 'Overview';

  @override
  String get diaryThemes => 'What you talked about';

  @override
  String get diaryNoThemes => 'No themes to summarize';

  @override
  String get diaryBlindspots => 'Points you may have missed';

  @override
  String get diaryArchives => 'Archived today';

  @override
  String get diaryGenerate => 'Generate';

  @override
  String get diaryGenerating => 'Generating…';

  @override
  String get diaryNoDiary => 'No diary for this date yet';

  @override
  String get diaryNoDiaryMonth => 'No diary this month yet';

  @override
  String get diaryHeatHint => 'Darker means more content that day';

  @override
  String get timeYesterday => 'Yesterday';

  @override
  String get diaryPrevMonth => 'Previous month';

  @override
  String get diaryNextMonth => 'Next month';

  @override
  String diaryListMeta(int themes, int blindspots) {
    return '$themes themes · $blindspots blindspots';
  }

  @override
  String get diaryShelved => 'Shelved topics';

  @override
  String diaryShelvedSince(Object date, int n) {
    return 'Shelved $date · ${n}d ago';
  }

  @override
  String get diaryShelvedResolved => 'Picked up';

  @override
  String get shelvedStopRemind => 'Stop reminding';

  @override
  String shelvedStopRemindBody(Object topic) {
    return 'Stop reminding about \"$topic\"? It leaves the shelved ledger immediately.';
  }

  @override
  String get shelvedConfirmed => 'Confirmed';

  @override
  String get meAgents => 'Agents';

  @override
  String get meGeneral => 'General';

  @override
  String get meAbout => 'About';

  @override
  String get meAgentManage => 'Agent management';

  @override
  String get meVersion => 'Version';

  @override
  String get notifyServiceMode => 'Keep background connection';

  @override
  String get notifyServiceModeDesc =>
      'An always-on foreground service holds the stream so notifications arrive in seconds. Shows a persistent notification and costs battery; off falls back to 15-minute polling.';

  @override
  String get notifyServiceModeFailed =>
      'Could not enable: sign in to a server first';

  @override
  String get chatSuggest1 => 'Summarize the recent conversation';

  @override
  String get chatSuggest2 => 'Draft today\'s todo list';

  @override
  String get chatSuggest3 => 'Just chat';

  @override
  String get chatSend => 'Send';

  @override
  String get chatAttach => 'Attach files';

  @override
  String get chatAttachFiles => 'All files';

  @override
  String get chatAttachImages => 'Choose photos';

  @override
  String get chatAttachCamera => 'Take a photo';

  @override
  String get chatCameraError => 'Could not open the camera';

  @override
  String get chatCopy => 'Copy';

  @override
  String get chatFork => 'Fork conversation from here';

  @override
  String get chatResendHint =>
      'Sending rewinds to this message · Later messages are replaced';

  @override
  String get chatResendCancel => 'Cancel resend';

  @override
  String get chatResendLocateFailed =>
      'Can\'t locate this message: pull to refresh and try again';

  @override
  String get chatRewindBusy =>
      'A turn is still running. Stop it before resending';

  @override
  String get chatRewindForked =>
      'Later messages are referenced by a fork, so this can\'t be resent';

  @override
  String get kbClear => 'Clear';

  @override
  String get wikiEntity => 'Entities';

  @override
  String get wikiConcept => 'Concepts';

  @override
  String get wikiSource => 'Sources';

  @override
  String get wikiSearchHint => 'Search pages…';

  @override
  String get wikiNoPages =>
      'No wiki pages yet. Generate them in knowledge settings.';

  @override
  String get wikiNoMatch => 'No matching pages';

  @override
  String wikiStats(Object pages, Object links) {
    return '$pages pages · $links links';
  }

  @override
  String get wikiDeleteTitle => 'Delete page';

  @override
  String wikiDeleteConfirm(Object name) {
    return 'Delete \"$name\"? This cannot be undone.';
  }

  @override
  String get wikiKnowledgeGraph => 'Knowledge graph';

  @override
  String get wikiFit => 'Reset view';

  @override
  String get wikiOpen => 'Open';

  @override
  String get wikiViewInGraph => 'View in graph';

  @override
  String get wikiEditPage => 'Edit page';

  @override
  String get wikiTitleLabel => 'Title';

  @override
  String get wikiLoadFailed => 'Failed to load';

  @override
  String chatImReadOnlyHint(String channel) {
    return 'Read-only — this chat came in from the $channel channel';
  }

  @override
  String get chatImChannelBadge => 'Channel session (read-only)';

  @override
  String get kbEmpty => 'Nothing here yet';

  @override
  String get kbSelectToView => 'Select an item on the left';

  @override
  String get kbTomorrow => 'Tomorrow';

  @override
  String get kbNoDate => 'No date';

  @override
  String get kbAddTodo => 'New todo';

  @override
  String get kbTodoHint => 'Todo content';

  @override
  String get todoStatusPending => 'Pending';

  @override
  String get todoStatusInProgress => 'In progress';

  @override
  String get todoStatusDone => 'Done';

  @override
  String get todoStatusCancelled => 'Cancelled';

  @override
  String get kbStatus => 'Status';

  @override
  String get kbNotSet => 'Not set';

  @override
  String get kbDueDate => 'Date';

  @override
  String get kbStartDate => 'Start';

  @override
  String get kbEndDate => 'End';

  @override
  String get kbAddFlash => 'Capture a flash';

  @override
  String get kbFlashHint => 'A fleeting thought…';

  @override
  String get kbDeduped => 'Duplicate of an existing entry — skipped';

  @override
  String get kbAddBookmark => 'Save bookmark';

  @override
  String get kbTitleOptional => 'Title (optional)';

  @override
  String get kbPromote => 'Promote to article';

  @override
  String get kbPromoted => 'Promoted to article';

  @override
  String get kbGenerateInsights => 'Generate deep reading';

  @override
  String get kbInsights => 'Deep reading';

  @override
  String get kbOriginal => 'Original';

  @override
  String get kbCoreSummary => 'Summary';

  @override
  String get kbChapters => 'Chapters';

  @override
  String get kbSprouts => 'Sprouts';

  @override
  String get kbArchive => 'Archive';

  @override
  String get kbEdit => 'Edit';

  @override
  String get chatFiles => 'Files';

  @override
  String get chatWorkspace => 'Workspace';

  @override
  String get chatRefresh => 'Refresh';

  @override
  String get fileNoPreview => 'Preview not supported for this type';

  @override
  String get mediaPlayFailed => 'Playback failed';

  @override
  String get themeTitle => 'Appearance';

  @override
  String get fontSizeTitle => 'Font size';

  @override
  String get fontSmall => 'Small';

  @override
  String get fontMedium => 'Medium';

  @override
  String get fontLarge => 'Large';

  @override
  String get themeSystem => 'System';

  @override
  String get themeLight => 'Light';

  @override
  String get themeDark => 'Dark';

  @override
  String get kbQuotes => 'Quotes';

  @override
  String get kbActions => 'Actions';

  @override
  String get kbGenerating => 'Generating…';

  @override
  String get cardAdd => 'New card';

  @override
  String get cardQuestion => 'Question (front)';

  @override
  String get cardAnswer => 'Answer (back)';

  @override
  String get cardSource => 'Source';

  @override
  String get shareTargetTitle => 'Share to';

  @override
  String get shareToNote => 'Save as note';

  @override
  String get shareToNoteHint => 'Full text into a KB note';

  @override
  String get shareToChat => 'Send to chat';

  @override
  String get shareToChatHint => 'New or existing conversation';

  @override
  String get shareToArticle => 'Save as article';

  @override
  String get shareToArticleHint => 'Fetch & ingest the page';

  @override
  String get shareToBookmark => 'Save as bookmark';

  @override
  String get shareToBookmarkHint => 'Save the link to bookmarks';

  @override
  String get shareText => 'Text';

  @override
  String get shareLink => 'Link';

  @override
  String shareFiles(Object n) {
    return '$n files';
  }

  @override
  String get shareArticleDone =>
      'Saved as an article — see it in the knowledge base';

  @override
  String get shareNoteDone => 'Note saved';

  @override
  String get shareBookmarkDone => 'Bookmark added';

  @override
  String shareImages(Object n) {
    return '$n images';
  }

  @override
  String get shareFileOut => 'Share';

  @override
  String get sharePreparing => 'Preparing to share…';

  @override
  String get shareFileLink => 'Share link';

  @override
  String get shareLinkPreparing => 'Creating link…';

  @override
  String get downloadFile => 'Download';

  @override
  String get downloadPreparing => 'Downloading…';

  @override
  String get downloadDone => 'Saved to Downloads';

  @override
  String get printFile => 'Print';

  @override
  String get printPreparing => 'Preparing to print…';

  @override
  String get printFailed => 'Couldn\'t open the system print dialog';

  @override
  String get cardExcerpt => 'Original text';

  @override
  String get cardExplanation => 'Explanation';

  @override
  String cardFromDiary(Object date) {
    return 'From the $date diary';
  }

  @override
  String get cardViewWiki => 'View wiki page';

  @override
  String get cardDue => 'Due';

  @override
  String get cardActive => 'Active';

  @override
  String get cardMastered => 'Mastered';

  @override
  String get cardArchived => 'Archived';

  @override
  String cardReviewCount(Object count) {
    return '$count reviews';
  }

  @override
  String cardLapseCount(Object count) {
    return '$count lapses';
  }

  @override
  String get cardStart => 'Start review';

  @override
  String get cardReview => 'Card review';

  @override
  String get cardForgot => 'Forgot';

  @override
  String get cardFuzzy => 'Fuzzy';

  @override
  String get cardRemembered => 'Got it';

  @override
  String get cardTapToReveal => 'Tap to reveal';

  @override
  String get cardDone => 'Review complete!';

  @override
  String get cardDeleteConfirm => 'Delete this card? This cannot be undone';

  @override
  String get cardBack => 'Back';

  @override
  String get noteUntitled => 'Untitled note';

  @override
  String get noteNew => 'New note';

  @override
  String get noteDiscard => 'Discard unsaved changes?';

  @override
  String get exitAgain => 'Press back again to exit';

  @override
  String get noteBodyHint => 'Body (Markdown)';

  @override
  String get noteAttachments => 'Attachments (read-only)';

  @override
  String get tabProfile => 'Profile';

  @override
  String get tabModels => 'Models';

  @override
  String get tabContext => 'Context';

  @override
  String get tabCustomize => 'Replies';

  @override
  String get tabKnowledge => 'Knowledge';

  @override
  String get tabSkills => 'Skills';

  @override
  String get tabMcp => 'MCP';

  @override
  String get tabPlugins => 'Plugins';

  @override
  String get tabScheduler => 'Scheduler';

  @override
  String get tabRegexHooks => 'Regex hooks';

  @override
  String get tabRecall => 'Recall';

  @override
  String get tabVectorization => 'Vectorization';

  @override
  String get tabPrivacy => 'Privacy';

  @override
  String get tabUsage => 'Usage';

  @override
  String get tabChannels => 'Channels';

  @override
  String get tabName => 'Name';

  @override
  String get tabDescription => 'Description';

  @override
  String get tabModel => 'Model';

  @override
  String get settingsProvider => 'Provider';

  @override
  String get settingsModelInherit => 'Follow system default';

  @override
  String get tabCustomizeHint => 'Toggles take effect once saved';

  @override
  String get settingsSave => 'Save';

  @override
  String get settingsReload => 'Reload';

  @override
  String get settingsAdd => 'Add';

  @override
  String get settingsEmpty => 'Nothing here yet';

  @override
  String get settingsCenter => 'System settings';

  @override
  String get settingsGeneral => 'General';

  @override
  String get settingsModels => 'Models & providers';

  @override
  String get settingsAdvanced =>
      'Advanced (backup / cron / keys / diagnostics)';

  @override
  String get settingsBackup => 'Backups';

  @override
  String get settingsCron => 'Scheduled jobs';

  @override
  String get settingsApiKeys => 'API keys';

  @override
  String get settingsDiag => 'Diagnostic reports';

  @override
  String get webLoading => 'Loading…';

  @override
  String get webLoadFailed => 'Page failed to load';

  @override
  String get webReloginHint =>
      'If the session expired, sign in again and retry';

  @override
  String get mermaidHint => 'Mermaid diagram — tap to view full screen';

  @override
  String get noteWhiteboard => 'Whiteboard';

  @override
  String get chatOfflineHint => 'Offline cache — refreshes when back online';

  @override
  String get updateCheck => 'Check for updates';

  @override
  String get updateNone => 'You are up to date';

  @override
  String get updateAvailable => 'Update available';

  @override
  String get updateDownload => 'Download update';

  @override
  String get updateCheckFailed =>
      'Update check failed — try another line in Update proxy';

  @override
  String get updateProxyTitle => 'Update proxy';

  @override
  String get updateProxyDesc =>
      'Use a GitHub accelerator when direct access is slow; both the check and APK download use it';

  @override
  String get updateProxyAuto => 'Auto';

  @override
  String get updateProxyAutoDesc =>
      'Tries built-in lines in order, falls back to direct if all fail';

  @override
  String get updateProxyDirect => 'Direct (GitHub)';

  @override
  String get updateProxyDirectDesc => 'No proxy';

  @override
  String get updateProxyCustom => 'Custom proxy';

  @override
  String get updateProxyCustomHint => 'https://gh-proxy.com/';

  @override
  String get updateProxyInvalid =>
      'Enter a valid proxy base URL, e.g. https://gh-proxy.com/';

  @override
  String updateProxyUsing(Object proxy) {
    return 'Download via $proxy';
  }

  @override
  String get confirm => 'OK';

  @override
  String get drawerGroupAgent => 'Agent';

  @override
  String get drawerChats => 'Chats';

  @override
  String get drawerGroupBackgroundTasks => 'Background tasks';

  @override
  String get noBackgroundTasks => 'No background task chats';

  @override
  String get noBackgroundTasksDesc =>
      'Chats created by scheduled background runs will appear here.';

  @override
  String get seeAllChats => 'See all chats';

  @override
  String get noProjects => 'No projects yet';

  @override
  String get newProject => 'New project';

  @override
  String get newChatInProject => 'New chat in project';

  @override
  String get editProject => 'Edit project';

  @override
  String get deleteProject => 'Delete project';

  @override
  String get deleteProjectTitle => 'Delete project';

  @override
  String deleteProjectConfirm(Object name) {
    return 'Delete project \"$name\"?';
  }

  @override
  String projectDeleteBlocked(Object count) {
    return 'This project still has $count chats — delete or move them first.';
  }

  @override
  String get projectNameLabel => 'Name';

  @override
  String get projectDescriptionLabel => 'Description (optional)';

  @override
  String get dashHeroHint => 'Send a message to start';

  @override
  String get dashCardsTitle => 'Today\'s cards';

  @override
  String dashCardsDue(Object n) {
    return '$n due';
  }

  @override
  String get dashCardsNone => 'No cards due today';

  @override
  String dashCardsStreak(Object n) {
    return '$n-day streak';
  }

  @override
  String get dashCardsBrowse => 'Browse cards →';

  @override
  String get dashTodoTitle => 'Todos';

  @override
  String get dashTodoNone => 'Nothing open';

  @override
  String get dashTodoView => 'View todos →';

  @override
  String get dashTodoOverdue => 'Overdue';

  @override
  String get dashRecentTitle => 'Recent chats';

  @override
  String get dashRecentAll => 'More chats →';

  @override
  String get dashRecentNone => 'No chats yet';

  @override
  String get dashCronTitle => 'Scheduled jobs';

  @override
  String get dashCronNone => 'No jobs enabled';

  @override
  String get dashShelvedNone => 'Nothing shelved';

  @override
  String dashShelvedDaysAgo(int n) {
    return '${n}d ago';
  }

  @override
  String get dashShelvedView => 'Open diary →';

  @override
  String editorIssues(num count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count issues',
      one: '1 issue',
    );
    return '⚠ $_temp0';
  }

  @override
  String editorIssueGo(Object line) {
    return 'Line $line';
  }

  @override
  String get editorLintUnclosedCodeFence => 'Unclosed code fence (```)';

  @override
  String get editorLintUnclosedMathFence => 'Unclosed math block (\$\$)';

  @override
  String get editorLintOddDollars => 'Unpaired inline math delimiter (\$)';

  @override
  String get editorLintTableColumns =>
      'Table separator column count differs from header';

  @override
  String get settingsMaxTokens => 'Max tokens';

  @override
  String get settingsTemperature => 'Temperature';

  @override
  String get settingsMaxToolIterations => 'Max tool iterations';

  @override
  String get settingsPromptMode => 'Prompt mode';

  @override
  String get settingsGuidance => 'Guidance';

  @override
  String get settingsCompactionMode => 'Compaction mode';

  @override
  String get settingsCompactionThreshold => 'Compaction threshold';

  @override
  String get settingsLanguage => 'Language';

  @override
  String get settingsSplitReplies => 'Split replies';

  @override
  String get settingsAutoPersist => 'Auto persist';

  @override
  String get settingsSharedIdentity => 'Shared identity';

  @override
  String get settingsName => 'Name';

  @override
  String get settingsLangZh => '中文';

  @override
  String get settingsLangEn => 'English';

  @override
  String articleCharsCount(Object count) {
    return '$count chars';
  }

  @override
  String articleCharsWan(Object count) {
    return '${count}k chars';
  }
}
