// Copyright 2020 Samsung Electronics Co., Ltd. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "video_player_tizen_plugin.h"

#include <app_common.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/plugin_registrar.h>
#include <flutter/standard_method_codec.h>
#include <flutter_tizen.h>

#include <cstdint>
#include <map>
#include <memory>
#include <string>
#include <vector>

#include "log.h"
#include "messages.h"
#include "video_player.h"
#include "video_player_error.h"
#include "video_player_options.h"

namespace video_player_tizen {

class VideoPlayerTizenPlugin : public flutter::Plugin,
                               public TizenVideoPlayerApi {
 public:
  static void RegisterWithRegistrar(FlutterDesktopPluginRegistrarRef ref,
                                    flutter::PluginRegistrar *registrar);

  VideoPlayerTizenPlugin(FlutterDesktopPluginRegistrarRef ref,
                         flutter::PluginRegistrar *registrar);
  virtual ~VideoPlayerTizenPlugin();

  std::optional<FlutterError> Initialize() override;
  ErrorOr<TextureMessage> Create(const CreateMessage &msg) override;
  std::optional<FlutterError> Dispose(const TextureMessage &msg) override;
  std::optional<FlutterError> SetLooping(const LoopingMessage &msg) override;
  std::optional<FlutterError> SetVolume(const VolumeMessage &msg) override;
  std::optional<FlutterError> SetPlaybackSpeed(
      const PlaybackSpeedMessage &msg) override;
  std::optional<FlutterError> Play(const TextureMessage &msg) override;
  ErrorOr<PositionMessage> Position(const TextureMessage &msg) override;
  void SeekTo(
      const PositionMessage &msg,
      std::function<void(std::optional<FlutterError> reply)> result) override;
  std::optional<FlutterError> Pause(const TextureMessage &msg) override;
  std::optional<FlutterError> SetMixWithOthers(
      const MixWithOthersMessage &msg) override;
  std::optional<FlutterError> SetPreventsDisplaySleep(
      const PreventsDisplaySleepMessage &msg) override;
  ErrorOr<flutter::EncodableList> GetAudioTracks(
      const TextureMessage &msg) override;
  std::optional<FlutterError> SelectAudioTrack(
      const SelectAudioTrackMessage &msg) override;
  ErrorOr<flutter::EncodableList> GetVideoTracks(
      const TextureMessage &msg) override;
  std::optional<FlutterError> SelectVideoTrack(
      const SelectVideoTrackMessage &msg) override;

 private:
  void DisposeAllPlayers();
  void OnOverlayCall(
      const flutter::MethodCall<flutter::EncodableValue> &call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  FlutterDesktopPluginRegistrarRef registrar_ref_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> overlay_;
  int32_t window_width_ = 0;
  int32_t window_height_ = 0;
  flutter::PluginRegistrar *plugin_registrar_;
  flutter::TextureRegistrar *texture_registrar_;
  VideoPlayerOptions options_;
  std::map<int64_t, std::unique_ptr<VideoPlayer>> players_;
};

void VideoPlayerTizenPlugin::RegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef ref,
    flutter::PluginRegistrar *registrar) {
  auto plugin = std::make_unique<VideoPlayerTizenPlugin>(ref, registrar);
  registrar->AddPlugin(std::move(plugin));
}

VideoPlayerTizenPlugin::VideoPlayerTizenPlugin(
    FlutterDesktopPluginRegistrarRef ref, flutter::PluginRegistrar *registrar)
    : registrar_ref_(ref), plugin_registrar_(registrar) {
  texture_registrar_ = registrar->texture_registrar();
  overlay_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      registrar->messenger(), "vzor/video_overlay",
      &flutter::StandardMethodCodec::GetInstance());
  overlay_->SetMethodCallHandler([this](const auto &call, auto result) {
    OnOverlayCall(call, std::move(result));
  });

  TizenVideoPlayerApi::SetUp(registrar->messenger(), this);
}

VideoPlayerTizenPlugin::~VideoPlayerTizenPlugin() { DisposeAllPlayers(); }

void VideoPlayerTizenPlugin::DisposeAllPlayers() {
  for (const auto &[id, player] : players_) {
    player->Dispose();
  }
  players_.clear();
}

// "window" [width, height]: the next films on the TV's video plane (0: through
// Flutter); "is" id; "area" [id, x, y, width, height]; "part" [id, x, y, width,
// height] in millionths of the picture; "frames" id.
void VideoPlayerTizenPlugin::OnOverlayCall(
    const flutter::MethodCall<flutter::EncodableValue> &call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  std::vector<int32_t> n;
  if (call.arguments()) {
    if (auto *list = std::get_if<flutter::EncodableList>(call.arguments())) {
      for (const auto &v : *list) {
        n.push_back(static_cast<int32_t>(v.LongValue()));
      }
    }
  }
  if (call.method_name() == "window" && n.size() == 2) {
    window_width_ = n[0];
    window_height_ = n[1];
    return result->Success();
  }
  auto iter = n.empty() ? players_.end() : players_.find(n[0]);
  if (iter == players_.end()) {
    return result->Error("Invalid argument", "Player not found.");
  }
  if (call.method_name() == "is") {
    return result->Success(flutter::EncodableValue(iter->second->IsOverlay()));
  }
  if (call.method_name() == "frames") {
    return result->Success(flutter::EncodableValue(flutter::EncodableList{
        flutter::EncodableValue(iter->second->decoded_frames()),
        flutter::EncodableValue(iter->second->dropped_frames())}));
  }
  if (call.method_name() == "area" && n.size() == 5) {
    try {
      iter->second->SetDisplayArea(n[1], n[2], n[3], n[4]);
      return result->Success();
    } catch (const VideoPlayerError &error) {
      return result->Error(error.code(), error.message());
    }
  }
  if (call.method_name() == "part" && n.size() == 5) {
    try {
      iter->second->SetPicturePart(n[1] / 1e6, n[2] / 1e6, n[3] / 1e6,
                                   n[4] / 1e6);
      return result->Success();
    } catch (const VideoPlayerError &error) {
      return result->Error(error.code(), error.message());
    }
  }
  result->NotImplemented();
}

std::optional<FlutterError> VideoPlayerTizenPlugin::Initialize() {
  DisposeAllPlayers();
  return std::nullopt;
}

ErrorOr<TextureMessage> VideoPlayerTizenPlugin::Create(
    const CreateMessage &msg) {
  std::string uri;
  flutter::EncodableMap http_headers = {};

  if (msg.asset() && !msg.asset()->empty()) {
    char *res_path = app_get_resource_path();
    if (res_path) {
      uri = uri + res_path + "flutter_assets/" + *msg.asset();
      free(res_path);
    } else {
      return FlutterError("Internal error", "Failed to get resource path.");
    }
  } else if (msg.uri() && !msg.uri()->empty()) {
    uri = *msg.uri();

    const flutter::EncodableMap &http_headers_map = msg.http_headers();
    if (!http_headers_map.empty()) {
      http_headers = http_headers_map;
    }
  } else {
    return FlutterError("Invalid argument", "Either asset or uri must be set.");
  }
  LOG_DEBUG("[VideoPlayerTizenPlugin] uri: %s", uri.c_str());

  int64_t texture_id = 0;
  try {
    FlutterDesktopViewRef view =
        window_width_ > 0 ? FlutterDesktopPluginRegistrarGetView(registrar_ref_)
                          : nullptr;
    auto player = std::make_unique<VideoPlayer>(
        plugin_registrar_, texture_registrar_, uri, options_, http_headers,
        view ? FlutterDesktopViewGetNativeHandle(view) : nullptr, window_width_,
        window_height_);
    texture_id = player->GetTextureId();
    players_[texture_id] = std::move(player);
  } catch (const VideoPlayerError &error) {
    return FlutterError(error.code(), error.message());
  }

  TextureMessage result(texture_id);
  return result;
}

std::optional<FlutterError> VideoPlayerTizenPlugin::Dispose(
    const TextureMessage &msg) {
  auto iter = players_.find(msg.texture_id());
  if (iter != players_.end()) {
    iter->second->Dispose();
    players_.erase(iter);
  }
  return std::nullopt;
}

std::optional<FlutterError> VideoPlayerTizenPlugin::SetLooping(
    const LoopingMessage &msg) {
  auto iter = players_.find(msg.texture_id());
  if (iter == players_.end()) {
    return FlutterError("Invalid argument", "Player not found.");
  }
  try {
    iter->second->SetLooping(msg.is_looping());
  } catch (const VideoPlayerError &error) {
    return FlutterError(error.code(), error.message());
  }

  return std::nullopt;
}

std::optional<FlutterError> VideoPlayerTizenPlugin::SetVolume(
    const VolumeMessage &msg) {
  auto iter = players_.find(msg.texture_id());
  if (iter == players_.end()) {
    return FlutterError("Invalid argument", "Player not found.");
  }
  try {
    iter->second->SetVolume(msg.volume());
  } catch (const VideoPlayerError &error) {
    return FlutterError(error.code(), error.message());
  }

  return std::nullopt;
}

std::optional<FlutterError> VideoPlayerTizenPlugin::SetPlaybackSpeed(
    const PlaybackSpeedMessage &msg) {
  auto iter = players_.find(msg.texture_id());
  if (iter == players_.end()) {
    return FlutterError("Invalid argument", "Player not found.");
  }
  try {
    iter->second->SetPlaybackSpeed(msg.speed());
  } catch (const VideoPlayerError &error) {
    return FlutterError(error.code(), error.message());
  }

  return std::nullopt;
}

std::optional<FlutterError> VideoPlayerTizenPlugin::Play(
    const TextureMessage &msg) {
  auto iter = players_.find(msg.texture_id());
  if (iter == players_.end()) {
    return FlutterError("Invalid argument", "Player not found.");
  }
  try {
    iter->second->Play();
  } catch (const VideoPlayerError &error) {
    return FlutterError(error.code(), error.message());
  }

  return std::nullopt;
}

std::optional<FlutterError> VideoPlayerTizenPlugin::Pause(
    const TextureMessage &msg) {
  auto iter = players_.find(msg.texture_id());
  if (iter == players_.end()) {
    return FlutterError("Invalid argument", "Player not found.");
  }
  try {
    iter->second->Pause();
  } catch (const VideoPlayerError &error) {
    return FlutterError(error.code(), error.message());
  }

  return std::nullopt;
}

ErrorOr<PositionMessage> VideoPlayerTizenPlugin::Position(
    const TextureMessage &msg) {
  auto iter = players_.find(msg.texture_id());
  if (iter == players_.end()) {
    return FlutterError("Invalid argument", "Player not found.");
  }

  int32_t position = 0;
  try {
    position = iter->second->GetPosition();
  } catch (const VideoPlayerError &error) {
    return FlutterError(error.code(), error.message());
  }

  PositionMessage result(msg.texture_id(), position);
  return result;
}

void VideoPlayerTizenPlugin::SeekTo(
    const PositionMessage &msg,
    std::function<void(std::optional<FlutterError> reply)> result) {
  auto iter = players_.find(msg.texture_id());
  if (iter == players_.end()) {
    result(FlutterError("Invalid argument", "Player not found."));
    return;
  }
  try {
    iter->second->SeekTo(msg.position(),
                         [result]() -> void { result(std::nullopt); });
  } catch (const VideoPlayerError &error) {
    result(FlutterError(error.code(), error.message()));
  }
}

std::optional<FlutterError> VideoPlayerTizenPlugin::SetMixWithOthers(
    const MixWithOthersMessage &msg) {
  options_.SetMixWithOthers(msg.mix_with_others());
  return std::nullopt;
}

std::optional<FlutterError> VideoPlayerTizenPlugin::SetPreventsDisplaySleep(
    const PreventsDisplaySleepMessage &msg) {
  auto iter = players_.find(msg.texture_id());
  if (iter == players_.end()) {
    return FlutterError("Invalid argument", "Player not found.");
  }
  iter->second->SetPreventsDisplaySleep(msg.prevents_display_sleep());

  return std::nullopt;
}

ErrorOr<flutter::EncodableList> VideoPlayerTizenPlugin::GetAudioTracks(
    const TextureMessage &msg) {
  auto iter = players_.find(msg.texture_id());
  if (iter == players_.end()) {
    return FlutterError("Invalid argument", "Player not found.");
  }

  flutter::EncodableList result;
  try {
    for (const AudioTrack &track : iter->second->GetAudioTracks()) {
      AudioTrackMessage message(track.index, track.is_selected);
      if (track.language) {
        message.set_language(*track.language);
      }
      result.push_back(flutter::CustomEncodableValue(message));
    }
  } catch (const VideoPlayerError &error) {
    return FlutterError(error.code(), error.message());
  }
  return result;
}

std::optional<FlutterError> VideoPlayerTizenPlugin::SelectAudioTrack(
    const SelectAudioTrackMessage &msg) {
  auto iter = players_.find(msg.texture_id());
  if (iter == players_.end()) {
    return FlutterError("Invalid argument", "Player not found.");
  }
  try {
    iter->second->SelectAudioTrack(msg.track_index());
  } catch (const VideoPlayerError &error) {
    return FlutterError(error.code(), error.message());
  }

  return std::nullopt;
}

ErrorOr<flutter::EncodableList> VideoPlayerTizenPlugin::GetVideoTracks(
    const TextureMessage &msg) {
  auto iter = players_.find(msg.texture_id());
  if (iter == players_.end()) {
    return FlutterError("Invalid argument", "Player not found.");
  }

  flutter::EncodableList result;
  try {
    for (const VideoTrack &track : iter->second->GetVideoTracks()) {
      result.push_back(flutter::CustomEncodableValue(VideoTrackMessage(
          track.bandwidth, track.width, track.height, track.is_selected)));
    }
  } catch (const VideoPlayerError &error) {
    return FlutterError(error.code(), error.message());
  }
  return result;
}

std::optional<FlutterError> VideoPlayerTizenPlugin::SelectVideoTrack(
    const SelectVideoTrackMessage &msg) {
  auto iter = players_.find(msg.texture_id());
  if (iter == players_.end()) {
    return FlutterError("Invalid argument", "Player not found.");
  }
  if (msg.bandwidth() > INT32_MAX || msg.width() > INT32_MAX ||
      msg.height() > INT32_MAX) {
    return FlutterError("Invalid argument", "Video track is out of range.");
  }
  try {
    iter->second->SelectVideoTrack(msg.bandwidth(), msg.width(), msg.height());
  } catch (const VideoPlayerError &error) {
    return FlutterError(error.code(), error.message());
  }

  return std::nullopt;
}

}  // namespace video_player_tizen

void VideoPlayerTizenPluginRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar) {
  video_player_tizen::VideoPlayerTizenPlugin::RegisterWithRegistrar(
      registrar,
      flutter::PluginRegistrarManager::GetInstance()
          ->GetRegistrar<flutter::PluginRegistrar>(registrar));
}
