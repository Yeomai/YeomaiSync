#pragma once
#include <windows.h>
#include <mmsystem.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <array>
#include <memory>
#include <string>
#include <vector>

#pragma comment(lib, "winmm.lib")

// Keep all waveOut buffers alive until the driver releases their headers.
class MicOutput {
  struct Block {
    WAVEHDR header{};
    std::array<char, 4096> bytes{};
  };
  HWAVEOUT output_ = nullptr;
  std::array<Block, 5> pool_{};

 public:
  ~MicOutput() { Stop(); }
  void Stop() {
    if (!output_) return;
    waveOutReset(output_);
    for (auto& block : pool_) {
      waveOutUnprepareHeader(output_, &block.header, sizeof(WAVEHDR));
      block.header = {};
    }
    waveOutClose(output_);
    output_ = nullptr;
  }
  bool Start() {
    Stop();
    WAVEFORMATEX format{WAVE_FORMAT_PCM, 1, 16000, 32000, 2, 16, 0};
    for (UINT i = 0; i < waveOutGetNumDevs(); ++i) {
      WAVEOUTCAPSW caps{};
      if (waveOutGetDevCapsW(i, &caps, sizeof(caps)) == MMSYSERR_NOERROR &&
          std::wstring(caps.szPname).find(L"CABLE Input") == 0 &&
          waveOutOpen(&output_, i, &format, 0, 0, CALLBACK_NULL) == MMSYSERR_NOERROR)
        return true;
    }
    return false;
  }
  bool Write(const std::vector<uint8_t>& data) {
    if (!output_ || data.empty() || data.size() > 4096) return false;
    for (auto& block : pool_) {
      auto& header = block.header;
      if (header.dwFlags & WHDR_INQUEUE) continue;
      if (header.dwFlags & WHDR_PREPARED)
        waveOutUnprepareHeader(output_, &header, sizeof(header));
      memcpy(block.bytes.data(), data.data(), data.size());
      header = {};
      header.lpData = block.bytes.data();
      header.dwBufferLength = static_cast<DWORD>(data.size());
      return waveOutPrepareHeader(output_, &header, sizeof(header)) == MMSYSERR_NOERROR &&
             waveOutWrite(output_, &header, sizeof(header)) == MMSYSERR_NOERROR;
    }
    return true;
  }
};

inline void RegisterMicOutput(flutter::BinaryMessenger* messenger) {
  using Value = flutter::EncodableValue;
  flutter::MethodChannel<Value> channel(messenger, "yeomai/audio",
      &flutter::StandardMethodCodec::GetInstance());
  channel.SetMethodCallHandler([audio = std::make_shared<MicOutput>()](const auto& call, auto result) {
    if (call.method_name() == "start") {
      if (!audio->Start()) return result->Error("output", "VB-CABLE unavailable");
    } else if (call.method_name() == "write") {
      const auto* bytes = std::get_if<std::vector<uint8_t>>(call.arguments());
      if (!bytes || !audio->Write(*bytes)) return result->Error("write", "VB-CABLE error");
    } else if (call.method_name() == "stop") {
      audio->Stop();
    } else {
      return result->NotImplemented();
    }
    result->Success();
  });
}
