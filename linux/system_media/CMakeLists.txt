# Optional distro-owned GStreamer backend. The main runner does not link it:
# an installation without the distro codecs must still open xVeil normally.
pkg_check_modules(XVEIL_GST QUIET IMPORTED_TARGET
  gstreamer-1.0 gstreamer-app-1.0 gstreamer-video-1.0)
if(XVEIL_GST_FOUND)
  add_library(xveil_system_media SHARED system_media_plugin.cc)
  apply_standard_settings(xveil_system_media)
  target_link_libraries(xveil_system_media PRIVATE flutter PkgConfig::GTK PkgConfig::XVEIL_GST)
  set_target_properties(xveil_system_media PROPERTIES CXX_VISIBILITY_PRESET hidden INSTALL_RPATH "$ORIGIN")
endif()
