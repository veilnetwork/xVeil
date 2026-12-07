#include <flutter_linux/flutter_linux.h>
#include <gst/app/gstappsink.h>
#include <gst/gst.h>
#include <gst/video/video.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstring>
#include <cstdlib>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

namespace {

struct Pixels {
  std::mutex mutex;
  std::vector<uint8_t> latest{0, 0, 0, 255};
  std::vector<uint8_t> render;
  uint32_t width = 1, height = 1;
  bool has_video = false;
  std::atomic<bool> active{true};
  std::atomic<bool> notice_pending{false};
};

typedef struct _SystemTexture {
  FlPixelBufferTexture parent_instance;
  Pixels* pixels;
} SystemTexture;

typedef struct _SystemTextureClass {
  FlPixelBufferTextureClass parent_class;
} SystemTextureClass;

G_DEFINE_TYPE(SystemTexture, system_texture, fl_pixel_buffer_texture_get_type())

gboolean CopyPixels(FlPixelBufferTexture* texture, const uint8_t** buffer,
                    uint32_t* width, uint32_t* height, GError**) {
  auto* pixels = reinterpret_cast<SystemTexture*>(texture)->pixels;
  std::lock_guard<std::mutex> lock(pixels->mutex);
  pixels->render.resize(pixels->latest.size());
  std::memcpy(pixels->render.data(), pixels->latest.data(), pixels->latest.size());
  *buffer = pixels->render.data();
  *width = pixels->width;
  *height = pixels->height;
  return TRUE;
}

void FinalizeTexture(GObject* object) {
  delete reinterpret_cast<SystemTexture*>(object)->pixels;
  G_OBJECT_CLASS(system_texture_parent_class)->finalize(object);
}

void system_texture_class_init(SystemTextureClass* klass) {
  FL_PIXEL_BUFFER_TEXTURE_CLASS(klass)->copy_pixels = CopyPixels;
  G_OBJECT_CLASS(klass)->finalize = FinalizeTexture;
}

void system_texture_init(SystemTexture* texture) {
  texture->pixels = new Pixels();
  // A texture callback may still be consumed by the render thread. Reserve
  // a stable backing address throughout this registered texture lifetime.
  texture->pixels->render.reserve(4096u * 4096u * 4u);
}

constexpr gint64 kMaxPixelCount = 4096LL * 4096LL;

struct FrameNotice {
  FlTextureRegistrar* registrar;
  SystemTexture* texture;
};

gboolean NotifyFrame(gpointer pointer) {
  auto* notice = static_cast<FrameNotice*>(pointer);
  notice->texture->pixels->notice_pending.store(false);
  if (notice->texture->pixels->active.load()) {
    fl_texture_registrar_mark_texture_frame_available(
        notice->registrar, FL_TEXTURE(notice->texture));
  }
  return G_SOURCE_REMOVE;
}

void FreeNotice(gpointer pointer) {
  auto* notice = static_cast<FrameNotice*>(pointer);
  g_object_unref(notice->texture);
  g_object_unref(notice->registrar);
  delete notice;
}

class Player {
 public:
  explicit Player(FlTextureRegistrar* registrar) : registrar_(registrar) {}
  ~Player() { Close(); }

  bool Open(const std::string& uri, GstElement* audio_sink = nullptr) {
    uri_ = uri;
    texture_ = reinterpret_cast<SystemTexture*>(
        g_object_new(system_texture_get_type(), nullptr));
    if (!fl_texture_registrar_register_texture(registrar_, FL_TEXTURE(texture_))) {
      return false;
    }
    registered_ = true;
    id_ = fl_texture_get_id(FL_TEXTURE(texture_));
    playbin_ = gst_element_factory_make("playbin", nullptr);
    GstElement* sink = gst_element_factory_make("appsink", nullptr);
    if (playbin_ == nullptr || sink == nullptr) {
      if (sink) gst_object_unref(sink);
      return false;
    }
    GstCaps* caps = gst_caps_new_simple("video/x-raw", "format", G_TYPE_STRING,
                                        "RGBA", nullptr);
    g_object_set(sink, "caps", caps, "max-buffers", 2u, "drop", TRUE,
                 "enable-last-sample", FALSE, "sync", TRUE, nullptr);
    gst_caps_unref(caps);
    GstAppSinkCallbacks callbacks{};
    callbacks.new_preroll = &Player::Preroll;
    callbacks.new_sample = &Player::Sample;
    gst_app_sink_set_callbacks(GST_APP_SINK(sink), &callbacks, this, nullptr);
    sink_ = sink;
    // Keep one explicit reference to the sink until the pipeline is stopped.
    gst_object_ref_sink(sink_);
    // Playbin's default text overlay is off until the user selects embedded CC.
    guint flags = 0;
    g_object_get(playbin_, "flags", &flags, nullptr);
    flags &= ~(1u << 2);
    g_object_set(playbin_, "uri", uri.c_str(), "video-sink", sink_, "flags",
                 flags, nullptr);
    if (audio_sink) g_object_set(playbin_, "audio-sink", audio_sink, nullptr);
    g_signal_connect(playbin_, "source-setup", G_CALLBACK(SourceSetup), this);
    bus_ = gst_element_get_bus(playbin_);
    return gst_element_set_state(playbin_, GST_STATE_PAUSED) != GST_STATE_CHANGE_FAILURE;
  }

  int64_t id() const { return id_; }

  void Close() {
    if (texture_) texture_->pixels->active.store(false);
    if (playbin_) {
      // Stop source/decoder callbacks before releasing any memory used by them.
      gst_element_set_state(playbin_, GST_STATE_NULL);
      if (sink_) {
        GstAppSinkCallbacks callbacks{};
        gst_app_sink_set_callbacks(GST_APP_SINK(sink_), &callbacks, nullptr, nullptr);
      }
      gst_object_unref(playbin_);
      playbin_ = nullptr;
    }
    if (sink_) {
      gst_object_unref(sink_);
      sink_ = nullptr;
    }
    if (bus_) {
      gst_object_unref(bus_);
      bus_ = nullptr;
    }
    if (texture_) {
      if (registered_) fl_texture_registrar_unregister_texture(registrar_, FL_TEXTURE(texture_));
      g_object_unref(texture_);
      texture_ = nullptr;
    }
  }

  bool SetPlaying(bool playing) {
    if (!playbin_ || failed_) return false;
    const auto state = playing ? GST_STATE_PLAYING : GST_STATE_PAUSED;
    if (gst_element_set_state(playbin_, state) == GST_STATE_CHANGE_FAILURE) return false;
    playing_ = playing;
    return true;
  }

  bool Seek(int64_t ms, double rate) {
    if (!playbin_ || failed_ || ms < 0 || !std::isfinite(rate) ||
        rate < 0.5 || rate > 2.0 || ms > G_MAXINT64 / GST_MSECOND) return false;
    if (!gst_element_seek(playbin_, rate, GST_FORMAT_TIME,
                          static_cast<GstSeekFlags>(GST_SEEK_FLAG_FLUSH | GST_SEEK_FLAG_ACCURATE),
                          GST_SEEK_TYPE_SET, ms * GST_MSECOND,
                          GST_SEEK_TYPE_NONE, GST_CLOCK_TIME_NONE)) return false;
    rate_ = rate;
    pending_seek_ms_ = ms;
    pending_seek_expires_ = g_get_monotonic_time() + 3 * G_USEC_PER_SEC;
    ended_ = false;
    return true;
  }

  bool ChangeRate(double rate) {
    // A seek is asynchronous: a position query immediately after it still
    // returns the old clock. Preserve its target when changing rate.
    return Seek(pending_seek_ms_ >= 0 && g_get_monotonic_time() < pending_seek_expires_ ? pending_seek_ms_ : Position(), rate);
  }
  bool SeekPosition(int64_t ms) { return Seek(ms, rate_); }
  bool Volume(double value) {
    if (!playbin_ || !std::isfinite(value) || value < 0 || value > 1) return false;
    g_object_set(playbin_, "volume", value, nullptr);
    return true;
  }

  int64_t Position() const {
    gint64 ns = 0;
    if (playbin_) gst_element_query_position(playbin_, GST_FORMAT_TIME, &ns);
    return std::max<gint64>(0, ns / GST_MSECOND);
  }

  int64_t Duration() const {
    gint64 ns = 0;
    if (playbin_) gst_element_query_duration(playbin_, GST_FORMAT_TIME, &ns);
    return std::max<gint64>(0, ns / GST_MSECOND);
  }

  void SetLooping(bool value) { looping_ = value; }

  FlValue* Poll() {
    while (bus_) {
      GstMessage* message = gst_bus_pop_filtered(bus_,
          static_cast<GstMessageType>(GST_MESSAGE_ERROR | GST_MESSAGE_EOS));
      if (!message) break;
      if (GST_MESSAGE_TYPE(message) == GST_MESSAGE_ERROR) {
        // Do not expose a URL, source filename, or decoder debug text.
        failed_ = true;
        playing_ = false;
      } else if (GST_MESSAGE_TYPE(message) == GST_MESSAGE_EOS) {
        if (looping_ && SeekPosition(0) && SetPlaying(true)) {
          ended_ = false;
        } else {
          ended_ = true;
          playing_ = false;
        }
      }
      gst_message_unref(message);
    }
    GstState current = GST_STATE_NULL, pending = GST_STATE_VOID_PENDING;
    if (playbin_) {
      if (gst_element_get_state(playbin_, &current, &pending, 0) ==
          GST_STATE_CHANGE_FAILURE) failed_ = true;
    }
    auto* result = fl_value_new_map();
    const auto duration = Duration();
    fl_value_set_string_take(result, "ready", fl_value_new_bool(
        !failed_ && current >= GST_STATE_PAUSED && duration > 0));
    fl_value_set_string_take(result, "duration", fl_value_new_int(duration));
    const auto position = Position();
    if (pending_seek_ms_ >= 0 && (std::llabs(position - pending_seek_ms_) <= 500 || g_get_monotonic_time() >= pending_seek_expires_))
      pending_seek_ms_ = -1;
    fl_value_set_string_take(result, "position", fl_value_new_int(position));
    fl_value_set_string_take(result, "playing", fl_value_new_bool(playing_));
    fl_value_set_string_take(result, "ended", fl_value_new_bool(ended_));
    fl_value_set_string_take(result, "error", fl_value_new_bool(failed_));
    {
      std::lock_guard<std::mutex> lock(texture_->pixels->mutex);
      fl_value_set_string_take(result, "width", fl_value_new_int(
          texture_->pixels->has_video ? texture_->pixels->width : 0));
      fl_value_set_string_take(result, "height", fl_value_new_int(
          texture_->pixels->has_video ? texture_->pixels->height : 0));
    }
    return result;
  }

  FlValue* Tracks(bool text) const {
    auto* list = fl_value_new_list();
    if (!playbin_) return list;
    gint count = 0, selected = -1;
    g_object_get(playbin_, text ? "n-text" : "n-audio", &count,
                 text ? "current-text" : "current-audio", &selected, nullptr);
    guint flags = 0;
    if (text) g_object_get(playbin_, "flags", &flags, nullptr);
    for (int i = 0; i < std::min(count, 128); ++i) {
      auto* item = fl_value_new_map();
      fl_value_set_string_take(item, "id", fl_value_new_int(i));
      fl_value_set_string_take(item, "selected",
          fl_value_new_bool(i == selected && (!text || (flags & (1u << 2)))));
      GstTagList* tags = nullptr;
      g_signal_emit_by_name(playbin_, text ? "get-text-tags" : "get-audio-tags", i, &tags);
      if (tags) {
        gchar* value = nullptr;
        if (gst_tag_list_get_string(tags, GST_TAG_LANGUAGE_CODE, &value)) {
          if (strlen(value) <= 256 && g_utf8_validate(value, -1, nullptr))
            fl_value_set_string_take(item, "language", fl_value_new_string(value));
          g_free(value);
        }
        value = nullptr;
        if (gst_tag_list_get_string(tags, GST_TAG_TITLE, &value)) {
          if (strlen(value) <= 1024 && g_utf8_validate(value, -1, nullptr))
            fl_value_set_string_take(item, "title", fl_value_new_string(value));
          g_free(value);
        }
        gst_tag_list_unref(tags);
      }
      fl_value_append_take(list, item);
    }
    return list;
  }

  bool SelectTrack(bool text, int64_t index) {
    if (!playbin_) return false;
    gint count = 0;
    g_object_get(playbin_, text ? "n-text" : "n-audio", &count, nullptr);
    if (index >= count || index < (text ? -1 : 0)) return false;
    guint flags = 0;
    if (text) {
      g_object_get(playbin_, "flags", &flags, nullptr);
      if (index < 0) flags &= ~(1u << 2);
      else flags |= (1u << 2);
      g_object_set(playbin_, "flags", flags, nullptr);
      if (index < 0) return true;
    }
    g_object_set(playbin_, text ? "current-text" : "current-audio",
                 static_cast<gint>(index), nullptr);
    return true;
  }

 private:
  static void SourceSetup(GstElement*, GstElement* source, gpointer user) {
    const auto* player = static_cast<Player*>(user);
    if (GST_IS_URI_HANDLER(source)) {
      gchar* uri = gst_uri_handler_get_uri(GST_URI_HANDLER(source));
      const bool allowed = uri && player->uri_ == uri;
      g_free(uri);
      if (!allowed) {
        gst_element_set_locked_state(source, TRUE);
        GST_ELEMENT_ERROR(source, RESOURCE, OPEN_READ, ("Unsupported media source"), (nullptr));
        return;
      }
    }
    // Our server is on loopback; never ask a system proxy to handle its data.
    GObjectClass* klass = G_OBJECT_GET_CLASS(source);
    if (g_object_class_find_property(klass, "proxy")) g_object_set(source, "proxy", "", nullptr);
    if (g_object_class_find_property(klass, "automatic-redirect"))
      g_object_set(source, "automatic-redirect", FALSE, nullptr);
    if (g_object_class_find_property(klass, "timeout")) g_object_set(source, "timeout", 5u, nullptr);
  }

  static GstFlowReturn Sample(GstAppSink* sink, gpointer user) {
    return static_cast<Player*>(user)->CopySample(gst_app_sink_pull_sample(sink));
  }
  static GstFlowReturn Preroll(GstAppSink* sink, gpointer user) {
    return static_cast<Player*>(user)->CopySample(gst_app_sink_pull_preroll(sink));
  }

  GstFlowReturn CopySample(GstSample* sample) {
    if (!sample) return GST_FLOW_EOS;
    GstVideoInfo info;
    gst_video_info_init(&info);
    GstBuffer* buffer = gst_sample_get_buffer(sample);
    GstCaps* caps = gst_sample_get_caps(sample);
    GstVideoFrame frame;
    bool valid = buffer && caps && gst_video_info_from_caps(&info, caps);
    if (valid) {
      const gint width = GST_VIDEO_INFO_WIDTH(&info), height = GST_VIDEO_INFO_HEIGHT(&info);
      valid = width > 0 && height > 0 && width <= 4096 && height <= 4096 &&
              static_cast<gint64>(width) * height <= kMaxPixelCount &&
              GST_VIDEO_INFO_FORMAT(&info) == GST_VIDEO_FORMAT_RGBA;
      if (valid && gst_video_frame_map(&frame, &info, buffer, GST_MAP_READ)) {
        const auto stride = GST_VIDEO_FRAME_PLANE_STRIDE(&frame, 0);
        auto* pixels = texture_->pixels;
        if (stride >= width * 4 && pixels->active.load()) {
          const auto* data = static_cast<const uint8_t*>(GST_VIDEO_FRAME_PLANE_DATA(&frame, 0));
          {
            std::lock_guard<std::mutex> lock(pixels->mutex);
            pixels->latest.resize(static_cast<size_t>(width) * height * 4);
            for (int y = 0; y < height; ++y) {
              std::memcpy(pixels->latest.data() + static_cast<size_t>(y) * width * 4,
                          data + static_cast<size_t>(y) * stride, width * 4);
            }
            pixels->width = width;
            pixels->height = height;
            pixels->has_video = true;
          }
          if (!pixels->notice_pending.exchange(true)) {
            auto* notice = new FrameNotice{
                FL_TEXTURE_REGISTRAR(g_object_ref(registrar_)),
                reinterpret_cast<SystemTexture*>(g_object_ref(texture_))};
            g_main_context_invoke_full(nullptr, G_PRIORITY_DEFAULT, NotifyFrame, notice, FreeNotice);
          }
        }
        gst_video_frame_unmap(&frame);
      }
    }
    gst_sample_unref(sample);
    return valid ? GST_FLOW_OK : GST_FLOW_ERROR;
  }

  std::string uri_;
  FlTextureRegistrar* registrar_;
  SystemTexture* texture_ = nullptr;
  GstElement* playbin_ = nullptr;
  GstElement* sink_ = nullptr;
  GstBus* bus_ = nullptr;
  int64_t id_ = 0;
  bool registered_ = false, failed_ = false, ended_ = false, playing_ = false, looping_ = false;
  double rate_ = 1.0;
  int64_t pending_seek_ms_ = -1;
  gint64 pending_seek_expires_ = 0;
};

bool ValidUri(const char* uri) {
  if (!uri) return false;
  const std::string value(uri);
  const std::string prefix("http://127.0.0.1:");
  if (value.compare(0, prefix.size(), prefix) != 0) return false;
  const auto path = value.find("/m/", prefix.size());
  if (path == std::string::npos || path == prefix.size() ||
      path - prefix.size() > 5 || value.size() - path - 3 != 32) return false;
  if (!std::all_of(value.begin()+prefix.size(), value.begin()+path,
                   [](char c){return c >= '0' && c <= '9';})) return false;
  const auto port = std::stoi(value.substr(prefix.size(), path-prefix.size()));
  if (port <= 0 || port > 65535) return false;
  return std::all_of(value.begin()+path+3, value.end(), [](char c) {
    return (c >= 'a' && c <= 'f') || (c >= '0' && c <= '9');
  });
}

struct Backend {
  explicit Backend(FlTextureRegistrar* registrar) : registrar(registrar) {}
  FlTextureRegistrar* registrar;
  std::unordered_map<int64_t,std::unique_ptr<Player>> players;
};

FlValue* Arg(FlValue* args, const char* key, FlValueType type) {
  if (!args || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) return nullptr;
  FlValue* value = fl_value_lookup_string(args, key);
  return value && fl_value_get_type(value) == type ? value : nullptr;
}
void Error(FlMethodCall* call) {
  fl_method_call_respond_error(call, "system-media", "System media operation failed", nullptr, nullptr);
}
void Bool(FlMethodCall* call, bool value) {
  g_autoptr(FlValue) result = fl_value_new_bool(value);
  fl_method_call_respond_success(call, result, nullptr);
}
void Int(FlMethodCall* call, int64_t value) {
  g_autoptr(FlValue) result = fl_value_new_int(value);
  fl_method_call_respond_success(call, result, nullptr);
}

bool Available() {
  static const bool available = []() {
    GError* error = nullptr;
    if (!gst_init_check(nullptr, nullptr, &error)) {
      if (error) g_error_free(error);
      return false;
    }
    GstElementFactory* playbin = gst_element_factory_find("playbin");
    GstElementFactory* appsink = gst_element_factory_find("appsink");
    const bool ok = playbin && appsink;
    // A library item is a self-contained file, not an HLS/DASH URL manifest.
    // Disable adaptive manifest demuxers in this private player process.
    for (const char* name : {"hlsdemux", "hlsdemux2", "dashdemux", "dashdemux2", "mssdemux"}) {
      GstPluginFeature* feature = gst_registry_find_feature(gst_registry_get(), name, GST_TYPE_ELEMENT_FACTORY);
      if (feature) {
        gst_plugin_feature_set_rank(feature, GST_RANK_NONE);
        gst_object_unref(feature);
      }
    }
    if (playbin) gst_object_unref(playbin);
    if (appsink) gst_object_unref(appsink);
    return ok;
  }();
  return available;
}

void Handle(FlMethodChannel*, FlMethodCall* call, gpointer user) {
  auto& backend = *static_cast<Backend*>(user);
  const char* method = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  if (g_str_equal(method,"available")) {
    Bool(call,Available()); return;
  }
  if (g_str_equal(method,"create")) {
    FlValue* uri = Arg(args,"uri",FL_VALUE_TYPE_STRING);
    if (!Available() || !uri || !ValidUri(fl_value_get_string(uri)) || !backend.players.empty()) {
      Error(call); return;
    }
    auto p = std::make_unique<Player>(backend.registrar);
    if (!p->Open(fl_value_get_string(uri))) { Error(call); return; }
    const auto id = p->id();
    backend.players[id] = std::move(p);
    Int(call,id); return;
  }
  auto* idArg = Arg(args,"id",FL_VALUE_TYPE_INT);
  if (!idArg) { Error(call);return; }
  const auto id = fl_value_get_int(idArg);
  auto it = backend.players.find(id);
  if (g_str_equal(method,"dispose")) {
    if (it != backend.players.end()) backend.players.erase(it);
    Bool(call,true); return;
  }
  if (it == backend.players.end()) { Error(call);return; }
  auto& p = *it->second;
  if (g_str_equal(method,"poll")) {
    g_autoptr(FlValue) response = p.Poll();
    fl_method_call_respond_success(call,response,nullptr); return;
  }
  if (g_str_equal(method,"position")) { Int(call,p.Position());return; }
  if (g_str_equal(method,"play") || g_str_equal(method,"pause")) {
    if (p.SetPlaying(g_str_equal(method,"play"))) Bool(call,true); else Error(call);
    return;
  }
  if (g_str_equal(method,"seek")) {
    auto* value = Arg(args,"value",FL_VALUE_TYPE_INT);
    if (value && p.SeekPosition(fl_value_get_int(value))) Bool(call,true); else Error(call);
    return;
  }
  if (g_str_equal(method,"rate") || g_str_equal(method,"volume")) {
    auto* value = Arg(args,"value",FL_VALUE_TYPE_FLOAT);
    if (value && (g_str_equal(method,"rate") ? p.ChangeRate(fl_value_get_float(value)) : p.Volume(fl_value_get_float(value)))) Bool(call,true); else Error(call);
    return;
  }
  if (g_str_equal(method,"loop")) {
    auto* value = Arg(args,"value",FL_VALUE_TYPE_BOOL);
    if (!value) { Error(call);return; }
    p.SetLooping(fl_value_get_bool(value));Bool(call,true);return;
  }
  if (g_str_equal(method,"audioTracks") || g_str_equal(method,"textTracks")) {
    g_autoptr(FlValue) response = p.Tracks(g_str_equal(method,"textTracks"));
    fl_method_call_respond_success(call,response,nullptr);return;
  }
  if (g_str_equal(method,"audioTrack") || g_str_equal(method,"textTrack")) {
    auto* value = Arg(args,"value",FL_VALUE_TYPE_INT);
    if (value && p.SelectTrack(g_str_equal(method,"textTrack"),fl_value_get_int(value))) Bool(call,true);else Error(call);
    return;
  }
  fl_method_call_respond_not_implemented(call,nullptr);
}
}  // namespace

extern "C" __attribute__((visibility("default"))) void
xveil_system_media_register(FlView* view) {
  auto* engine = fl_view_get_engine(view);
  auto* backend = new Backend(fl_engine_get_texture_registrar(engine));
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  FlMethodChannel* channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(engine),"xveil/system_media",FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel,Handle,backend,
      [](gpointer pointer){delete static_cast<Backend*>(pointer);});
  g_object_set_data_full(G_OBJECT(view),"xveil-system-media-channel",channel,g_object_unref);
}
