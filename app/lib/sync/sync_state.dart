import '../model/device_presence.dart';
import '../model/favorites.dart';
import '../model/message.dart';
import '../model/pending_message.dart';
import 'realtime_connection.dart';

class SyncState {
  const SyncState({
    this.bootstrapped = false,
    this.loggedIn = false,
    this.username,
    this.currentDeviceName,
    this.serverUrl = '',
    this.messages = const [],
    this.favorites = const [],
    this.pending = const [],
    this.pendingStatus = const {},
    this.pendingErrors = const {},
    this.onlineDevices = const [],
    this.localDirectSupported = false,
    this.directTransferStatus,
    this.directTransferName,
    this.directTransferProgress,
    this.directFilePaths = const {},
    this.downloadProgress = const {},
    this.downloadedAttachments = const {},
    this.connection = ConnectionStatus.offline,
    this.loading = false,
    this.loadingMore = false,
    this.hasMore = false,
    this.error,
  });

  final bool bootstrapped;
  final bool loggedIn;
  final String? username;
  final String? currentDeviceName;
  final String serverUrl;
  final List<Message> messages;
  final List<FavoriteEntry> favorites;
  final List<PendingMessage> pending;
  final Map<String, PendingStatus> pendingStatus;
  final Map<String, String> pendingErrors;
  final List<DevicePresence> onlineDevices;
  final bool localDirectSupported;
  final String? directTransferStatus;
  final String? directTransferName;
  final double? directTransferProgress;
  final Map<String, String> directFilePaths;
  final Map<String, double> downloadProgress;
  final Set<String> downloadedAttachments;
  final ConnectionStatus connection;
  final bool loading;
  final bool loadingMore;
  final bool hasMore;
  final String? error;

  bool get online => connection == ConnectionStatus.online;

  bool isMessageFavorite(String messageId) =>
      favorites.any((favorite) => favorite.message.id == messageId);

  SyncState copyWith({
    bool? bootstrapped,
    bool? loggedIn,
    String? username,
    String? currentDeviceName,
    String? serverUrl,
    List<Message>? messages,
    List<FavoriteEntry>? favorites,
    List<PendingMessage>? pending,
    Map<String, PendingStatus>? pendingStatus,
    Map<String, String>? pendingErrors,
    List<DevicePresence>? onlineDevices,
    bool? localDirectSupported,
    String? directTransferStatus,
    String? directTransferName,
    double? directTransferProgress,
    Map<String, String>? directFilePaths,
    bool clearDirectState = false,
    Map<String, double>? downloadProgress,
    Set<String>? downloadedAttachments,
    ConnectionStatus? connection,
    bool? loading,
    bool? loadingMore,
    bool? hasMore,
    String? error,
    bool clearError = false,
  }) {
    return SyncState(
      bootstrapped: bootstrapped ?? this.bootstrapped,
      loggedIn: loggedIn ?? this.loggedIn,
      username: username ?? this.username,
      currentDeviceName: currentDeviceName ?? this.currentDeviceName,
      serverUrl: serverUrl ?? this.serverUrl,
      messages: messages ?? this.messages,
      favorites: favorites ?? this.favorites,
      pending: pending ?? this.pending,
      pendingStatus: pendingStatus ?? this.pendingStatus,
      pendingErrors: pendingErrors ?? this.pendingErrors,
      onlineDevices: onlineDevices ?? this.onlineDevices,
      localDirectSupported: localDirectSupported ?? this.localDirectSupported,
      directTransferStatus: clearDirectState
          ? null
          : directTransferStatus ?? this.directTransferStatus,
      directTransferName: clearDirectState
          ? null
          : directTransferName ?? this.directTransferName,
      directTransferProgress: clearDirectState
          ? null
          : directTransferProgress ?? this.directTransferProgress,
      directFilePaths: directFilePaths ?? this.directFilePaths,
      downloadProgress: downloadProgress ?? this.downloadProgress,
      downloadedAttachments:
          downloadedAttachments ?? this.downloadedAttachments,
      connection: connection ?? this.connection,
      loading: loading ?? this.loading,
      loadingMore: loadingMore ?? this.loadingMore,
      hasMore: hasMore ?? this.hasMore,
      error: clearError ? null : error ?? this.error,
    );
  }
}
