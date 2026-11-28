import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../platform/startup_service.dart';

class StartupState {
  const StartupState({
    required this.supported,
    this.enabled = false,
    this.loading = false,
  });

  final bool supported;
  final bool enabled;
  final bool loading;

  StartupState copyWith({bool? enabled, bool? loading}) {
    return StartupState(
      supported: supported,
      enabled: enabled ?? this.enabled,
      loading: loading ?? this.loading,
    );
  }
}

final startupProvider = NotifierProvider<StartupController, StartupState>(
  StartupController.new,
);

class StartupController extends Notifier<StartupState> {
  @override
  StartupState build() {
    final supported = StartupService.supported;
    if (supported) Future<void>.microtask(_load);
    return StartupState(supported: supported);
  }

  Future<void> _load() async {
    final enabled = await StartupService.isEnabled();
    state = state.copyWith(enabled: enabled);
  }

  Future<bool> setEnabled(bool enabled) async {
    state = state.copyWith(loading: true);
    try {
      final actual = await StartupService.setEnabled(enabled);
      state = state.copyWith(enabled: actual, loading: false);
      return actual == enabled;
    } catch (_) {
      state = state.copyWith(loading: false);
      return false;
    }
  }
}

