#import "YtDlpBridge.h"
#include <Python/Python.h>

@implementation ArionPython

static BOOL started = NO;

static void addPath(PyConfig *config, NSString *path) {
  wchar_t *wide = Py_DecodeLocale(path.UTF8String, NULL);
  PyWideStringList_Append(&config->module_search_paths, wide);
  PyMem_RawFree(wide);
}

static void start(void) {
  NSString *resources = NSBundle.mainBundle.resourcePath;
  PyPreConfig preconfig;
  PyPreConfig_InitIsolatedConfig(&preconfig);
  preconfig.utf8_mode = 1;
  if (PyStatus_Exception(Py_PreInitialize(&preconfig))) return;

  PyConfig config;
  PyConfig_InitIsolatedConfig(&config);
  config.buffered_stdio = 0;
  config.write_bytecode = 0;
  NSString *home = [resources stringByAppendingPathComponent:@"python"];
  wchar_t *wideHome = Py_DecodeLocale(home.UTF8String, NULL);
  PyConfig_SetString(&config, &config.home, wideHome);
  PyMem_RawFree(wideHome);
  config.module_search_paths_set = 1;
  NSString *lib = [NSString stringWithFormat:@"%@/lib/python%d.%d", home, PY_MAJOR_VERSION, PY_MINOR_VERSION];
  addPath(&config, lib);
  addPath(&config, [lib stringByAppendingPathComponent:@"lib-dynload"]);
  addPath(&config, [resources stringByAppendingPathComponent:@"app"]);
  addPath(&config, [resources stringByAppendingPathComponent:@"app_packages"]);

  PyStatus status = Py_InitializeFromConfig(&config);
  PyConfig_Clear(&config);
  if (PyStatus_Exception(status)) return;
  // Lets go of the interpreter so any thread can take it.
  PyEval_SaveThread();
  started = YES;
}

+ (NSString *)call:(NSString *)method json:(NSString *)json {
  static dispatch_once_t once;
  dispatch_once(&once, ^{ start(); });
  if (!started) return @"{\"error\": \"Python could not start\"}";

  PyGILState_STATE gil = PyGILState_Ensure();
  NSString *answer = @"{\"error\": \"yt-dlp could not be loaded\"}";
  PyObject *module = PyImport_ImportModule("arion_ytdlp");
  if (module != NULL) {
    PyObject *result = PyObject_CallMethod(module, "handle", "ss", method.UTF8String, json.UTF8String);
    if (result != NULL) {
      const char *text = PyUnicode_AsUTF8(result);
      if (text != NULL) answer = [NSString stringWithUTF8String:text];
      Py_DECREF(result);
    }
    Py_DECREF(module);
  }
  if (PyErr_Occurred()) {
    PyErr_Print();
    PyErr_Clear();
  }
  PyGILState_Release(gil);
  return answer;
}

@end
