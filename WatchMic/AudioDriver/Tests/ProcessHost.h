#pragma once
#include <CoreFoundation/CoreFoundation.h>
void TestOpen(const char *path);
int TestReceive(CFDataRef packet);
void TestRead(float *out);
void TestClose(void);
