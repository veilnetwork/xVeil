// Component smoke: actual GStreamer pipeline and Flutter texture interface,
// a fake registrar only replaces the GUI compositor. Run with a local fixture
// server and a media file containing two audio streams and embedded subtitles.
#include "../system_media_plugin.cc"
#include <chrono>
#include <iostream>
#include <thread>

typedef struct _ProbeRegistrar {
  GObject parent;
  int frames;
  int unregistered;
} ProbeRegistrar;
typedef struct _ProbeRegistrarClass {
  GObjectClass parent;
} ProbeRegistrarClass;

static void registrar_interface_init(FlTextureRegistrarInterface* iface);
G_DEFINE_TYPE_WITH_CODE(ProbeRegistrar, probe_registrar, G_TYPE_OBJECT,
    G_IMPLEMENT_INTERFACE(fl_texture_registrar_get_type(), registrar_interface_init))
static void probe_registrar_class_init(ProbeRegistrarClass*) {}
static void probe_registrar_init(ProbeRegistrar* registrar) {
  registrar->frames = 0;
  registrar->unregistered = 0;
}

static gboolean Register(FlTextureRegistrar*, FlTexture* texture) {
  FL_TEXTURE_GET_IFACE(texture)->set_id(texture, 123);
  return TRUE;
}
static gboolean Mark(FlTextureRegistrar* registrar, FlTexture* texture) {
  const uint8_t* bytes = nullptr;
  uint32_t w = 0, h = 0;
  auto* pixel_texture = FL_PIXEL_BUFFER_TEXTURE(texture);
  auto* klass = FL_PIXEL_BUFFER_TEXTURE_GET_CLASS(pixel_texture);
  if (klass->copy_pixels(pixel_texture, &bytes, &w, &h, nullptr) &&
      bytes && w > 1 && h > 1) {
    ++reinterpret_cast<ProbeRegistrar*>(registrar)->frames;
  }
  return TRUE;
}
static gboolean Unregister(FlTextureRegistrar* registrar, FlTexture*) {
  ++reinterpret_cast<ProbeRegistrar*>(registrar)->unregistered;
  return TRUE;
}
static void registrar_interface_init(FlTextureRegistrarInterface* iface) {
  iface->register_texture = Register;
  iface->mark_texture_frame_available = Mark;
  iface->unregister_texture = Unregister;
}

static void Pump() {
  while (g_main_context_iteration(nullptr, FALSE)) {}
  std::this_thread::sleep_for(std::chrono::milliseconds(30));
}
static bool Flag(FlValue* data, const char* key) {
  return fl_value_get_bool(fl_value_lookup_string(data, key));
}
static int64_t Number(FlValue* data,const char* key) {
  return fl_value_get_int(fl_value_lookup_string(data,key));
}

int main(int argc, char** argv) {
  const bool audio_only=argc==3&&std::string(argv[2])=="audio";
  if ((argc != 2 && !audio_only) || !Available() || !ValidUri(argv[1]) ||
      ValidUri("https://example.com/m/12345678901234567890123456789012")) return 1;
  auto* registrar = reinterpret_cast<ProbeRegistrar*>(g_object_new(probe_registrar_get_type(), nullptr));
  auto* audio_sink = gst_element_factory_make("fakesink", nullptr);
  if (!audio_sink) return 2;
  gst_object_ref_sink(audio_sink);
  g_object_set(audio_sink, "sync", TRUE, nullptr);
  int status=0;
  {
    Player player(FL_TEXTURE_REGISTRAR(registrar));
    if (!player.Open(argv[1],audio_sink)) return 3;
    bool ready=false;
    int64_t duration=0,width=0,height=0;
    for(int i=0;i<200;i++){
      Pump();
      g_autoptr(FlValue) poll=player.Poll();
      if(Flag(poll,"error"))return 4;
      if(Flag(poll,"ready")){
        ready=true;duration=Number(poll,"duration");width=Number(poll,"width");height=Number(poll,"height");break;
      }
    }
    g_autoptr(FlValue) audio=player.Tracks(false);
    g_autoptr(FlValue) text=player.Tracks(true);
    std::cout<<"ready="<<ready<<" duration="<<duration<<" size="<<width<<"x"<<height
             <<" audio="<<fl_value_get_length(audio)<<" text="<<fl_value_get_length(text)<<std::endl;
    if(!ready||duration<5000||fl_value_get_length(audio)<1||(!audio_only&&(width<=1||height<=1||fl_value_get_length(audio)<2||fl_value_get_length(text)<1)))return 5;
    if((!audio_only&&(!player.SelectTrack(false,1)||!player.SelectTrack(true,0)))||!player.Volume(0.0)||!player.SetPlaying(true))return 6;
    for(int i=0;i<35;i++)Pump();
    g_autoptr(FlValue) selected_audio=player.Tracks(false);
    g_autoptr(FlValue) selected_text=player.Tracks(true);
    if(!audio_only&&(!Flag(fl_value_get_list_value(selected_audio,1),"selected")||
       !Flag(fl_value_get_list_value(selected_text,0),"selected")))return 7;
    const auto position=player.Position();
    if(!player.SeekPosition(3000)||!player.ChangeRate(1.5))return 8;
    for(int i=0;i<30;i++)Pump();
    const auto sought=player.Position();
    std::cout<<"position="<<position<<" after_seek="<<sought<<" frames="<<registrar->frames<<std::endl;
    if(position<=0||sought<3000||sought>duration||(!audio_only&&registrar->frames<2))status=9;
    if(!player.SelectTrack(true,-1)||!player.SetPlaying(false))status=10;
    player.Close();
  }
  for(int i=0;i<5;i++)Pump();
  std::cout<<"unregistered="<<registrar->unregistered<<std::endl;
  if(registrar->unregistered!=1)status=11;
  g_object_unref(registrar);
  gst_object_unref(audio_sink);
  return status;
}
