#pragma once
#include <windows.h>
#include <mmsystem.h>
#include <mmddk.h>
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
  static bool IsCable(UINT id) {
    WAVEOUTCAPSW caps{};
    return waveOutGetDevCapsW(id, &caps, sizeof(caps)) == MMSYSERR_NOERROR &&
           std::wstring(caps.szPname).find(L"CABLE Input") == 0;
  }
  static bool Available() {
    for (UINT i = 0; i < waveOutGetNumDevs(); ++i)
      if (IsCable(i)) return true;
    return false;
  }
  bool Start(bool preview = false) {
    Stop();
    WAVEFORMATEX format{WAVE_FORMAT_PCM, 1, 16000, 32000, 2, 16, 0};
    if (preview) {
      UINT id = 0;
      DWORD flags = 0;
      WAVEOUTCAPSW caps{};
      if (waveOutMessage(reinterpret_cast<HWAVEOUT>(static_cast<INT_PTR>(-1)),
                         DRVM_MAPPER_PREFERRED_GET, reinterpret_cast<DWORD_PTR>(&id),
                         reinterpret_cast<DWORD_PTR>(&flags)) == MMSYSERR_NOERROR &&
          waveOutGetDevCapsW(id, &caps, sizeof(caps)) == MMSYSERR_NOERROR &&
          std::wstring(caps.szPname).find(L"CABLE In") != 0 &&
          std::wstring(caps.szPname).find(L"VB-Audio") == std::wstring::npos &&
          waveOutOpen(&output_, id, &format, 0, 0, CALLBACK_NULL) == MMSYSERR_NOERROR)
        return true;
      Stop();
      return false;
    }
    for (UINT i = 0; i < waveOutGetNumDevs(); ++i) {
      if (IsCable(i) &&
          waveOutOpen(&output_, i, &format, 0, 0, CALLBACK_NULL) == MMSYSERR_NOERROR)
        return true;
    }
    return false;
  }
  bool active() const { return output_ != nullptr; }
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
  channel.SetMethodCallHandler([audio = std::make_shared<MicOutput>(), preview = std::make_shared<MicOutput>()](const auto& call, auto result) {
    if (call.method_name() == "available")
      return result->Success(Value(MicOutput::Available()));
    if (call.method_name() == "preview") {
      preview->Stop();
      if (std::get<bool>(*call.arguments()) && (!audio->active() || !preview->Start(true)))
        return result->Error("preview", "No local output");
    } else if (call.method_name() == "start") {
      preview->Stop();
      if (!audio->Start()) return result->Error("output", "VB-CABLE unavailable");
    } else if (call.method_name() == "write") {
      const auto* bytes = std::get_if<std::vector<uint8_t>>(call.arguments());
      if (!bytes || !audio->Write(*bytes)) return result->Error("write", "VB-CABLE error");
      if (preview->active() && !preview->Write(*bytes)) {
        preview->Stop();
        return result->Success(Value(false));
      }
    } else if (call.method_name() == "stop") {
      preview->Stop();
      audio->Stop();
    } else {
      return result->NotImplemented();
    }
    result->Success();
  });
}
