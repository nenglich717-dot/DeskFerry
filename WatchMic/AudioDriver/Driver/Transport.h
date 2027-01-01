#pragma once
#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CoreFoundation.h>
#include <sys/types.h>

OSStatus DFWritePacket(pid_t pid, CFDataRef packet);
void DFReadInput(Float32 *out, UInt32 frames, Float64 sampleTime) CA_REALTIME_API;
void DFResetReader(void);
