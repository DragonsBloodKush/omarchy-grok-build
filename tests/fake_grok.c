#ifndef FAKE_TAG
#define FAKE_TAG "testbuild"
#endif
#include <stdio.h>
#include <string.h>
int main(int argc, char **argv) {
  if (argc > 1 && (!strcmp(argv[1], "--version") || !strcmp(argv[1], "version"))) {
    puts("grok " FAKE_VERSION " (" FAKE_TAG ")");
    return 0;
  }
  puts("fake grok");
  return 0;
}
