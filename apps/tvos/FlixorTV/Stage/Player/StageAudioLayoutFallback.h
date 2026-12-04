//
//  StageAudioLayoutFallback.h
//  FlixorTV
//
//  See StageAudioLayoutFallback.c.
//

#ifndef StageAudioLayoutFallback_h
#define StageAudioLayoutFallback_h

/// Installs the fallback once; later calls do nothing.
void flixor_install_audio_layout_fallback(void);
/// How many times the fallback has answered for the system, for the log.
int flixor_audio_layout_fallback_count(void);
/// 1 when the two calls were found and replaced in this app's binary.
int flixor_audio_layout_fallback_installed(void);

#endif
