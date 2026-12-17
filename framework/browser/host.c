#include <stdlib.h>

#include "component.h"

static char input[65536];
static int output_bytes;

/* The browser reads the result before making another call into Ruby. */
static const char *display(sp_String *label) {
  output_bytes = (int)sp_String_length(label);
  return sp_String_cstr(label);
}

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
  facet_client();
}

__attribute__((export_name("allocate_mount_input")))
char *allocate_mount_input(int length) {
  if (length < 0) return NULL;
  if (length <= (int)sizeof(input)) return input;
  return malloc(length);
}

__attribute__((export_name("release_mount_input")))
void release_mount_input(char *buffer) {
  if (buffer != input) free(buffer);
}

__attribute__((export_name("mount")))
int mount(const char *buffer, int length) {
  sp_String *text = sp_String_new_len(buffer, length);
  SP_GC_ROOT_STR(text);
  return sp_FacetClient_s_mount(text);
}

__attribute__((export_name("mount_with_scope")))
int mount_with_scope(const char *buffer, int length, int scope_length) {
  if (length < 0 || scope_length < 0 || scope_length > length) return -1;
  int props_length = length - scope_length;
  sp_String *text = sp_String_new_len(buffer, props_length);
  SP_GC_ROOT_STR(text);
  sp_String *scope = sp_String_new_len(buffer + props_length, scope_length);
  SP_GC_ROOT_STR(scope);
  return sp_FacetClient_s_mount_with_scope(text, scope);
}

__attribute__((export_name("value")))
const char *value(int handle) {
  return display(sp_FacetClient_s_value(handle));
}

__attribute__((export_name("request")))
const char *request(int handle) {
  return display(sp_FacetClient_s_request(handle));
}

__attribute__((export_name("focus")))
const char *focus(int handle) {
  return display(sp_FacetClient_s_focus(handle));
}

__attribute__((export_name("js")))
const char *js(int handle) {
  return display(sp_FacetClient_s_js(handle));
}

__attribute__((export_name("update")))
const char *update(int handle, int length) {
  if (length < 0 || length > (int)sizeof(input)) {
    output_bytes = 0;
    return "";
  }
  sp_String *text = sp_String_new_len(input, length);
  SP_GC_ROOT_STR(text);
  return display(sp_FacetClient_s_update(handle, text));
}

__attribute__((export_name("output_length")))
int output_length(void) {
  return output_bytes;
}

__attribute__((export_name("unmount")))
void unmount(int handle) {
  sp_FacetClient_s_unmount(handle);
}
