if(TARGET media_kit_video_plugin)
  foreach(_dependency
      media_kit_libs_windows_video_LIBMPV_VERIFY
      media_kit_libs_windows_video_ANGLE_EXTRACT)
    if(TARGET ${_dependency})
      add_dependencies(media_kit_video_plugin ${_dependency})
    endif()
  endforeach()
endif()
