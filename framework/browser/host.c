#include "component.h"

static char input[16384];

__attribute__((export_name("input_buffer")))
char *input_buffer(void) {
  return input;
}

__attribute__((export_name("input_capacity")))
int input_capacity(void) {
  return sizeof(input);
}

__attribute__((export_name("init")))
void init(void) {
  ruby_jsx_client();
}

__attribute__((export_name("update")))
int update(int length) {
  if (length < 0 || length > (int)sizeof(input)) return -1;
  sp_String *text = sp_String_new_len(input, length);
  SP_GC_ROOT_STR(text);
  return RUBY_JSX_UPDATE(text);
}
