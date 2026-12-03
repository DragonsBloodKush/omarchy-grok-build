#ifndef FAKE_TAG
#define FAKE_TAG "testbuild"
#endif
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
int main(int argc, char **argv) {
  /* Test hook: proves whether this file was executed. Unset in normal use. */
  const char *mark = getenv("FAKE_GROK_RAN");
  if (mark && mark[0]) {
    FILE *f = fopen(mark, "a");
    if (f) {
      fputs("ran\n", f);
      fclose(f);
    }
  }
  if (argc > 1 && (!strcmp(argv[1], "--version") || !strcmp(argv[1], "version"))) {
    puts("grok " FAKE_VERSION " (" FAKE_TAG ")");
    return 0;
  }
  puts("fake grok");
  return 0;
}
