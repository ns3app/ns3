/*
 * NS3 extension runtime prelude.
 *
 * Runs inside QuickJS before the extension script. It builds the documented
 * JavaScript API on top of a small set of native functions:
 *
 *   __native_http(method, url, body, headersJson) -> String(JSON)
 *   __native_clear_cookies()
 *   __native_storage(op, key, value) -> String? (JSON value)
 *   __native_credentials(op, key, value) -> String? (JSON value)
 *   __native_file(op, path, data) -> String(JSON)
 *   __native_log(level, message)
 *   __native_crypto(op, data, key) -> String
 *   __native_gobackend(op, argsJson) -> String
 *   __native_auth(op, argsJson) -> String(JSON)
 */
(function (g) {
  "use strict";

  /* ------------------------------------------------------------------ */
  /* helpers                                                             */
  /* ------------------------------------------------------------------ */
  function parseNative(text) {
    try {
      return JSON.parse(text);
    } catch (e) {
      return { error: "invalid native response" };
    }
  }

  function formatArgs(args) {
    var out = [];
    for (var i = 0; i < args.length; i++) {
      var value = args[i];
      if (typeof value === "string") {
        out.push(value);
      } else {
        try {
          out.push(JSON.stringify(value));
        } catch (e) {
          out.push(String(value));
        }
      }
    }
    return out.join(" ");
  }

  /* ------------------------------------------------------------------ */
  /* extension registration                                              */
  /* ------------------------------------------------------------------ */
  var extensionObject = null;
  var pendingCalls = {};
  var nextPendingCallId = 1;

  function errorMessage(error) {
    if (error && typeof error === "object") {
      if (error.message !== undefined && error.message !== null) {
        return String(error.message);
      }
      try {
        var encoded = JSON.stringify(error);
        if (encoded) return encoded;
      } catch (e) {
        /* fall back to String(error) */
      }
    }
    return String(error);
  }

  g.registerExtension = function (obj) {
    extensionObject = obj;
  };

  g.__call = function (name, argsJson) {
    if (!extensionObject) {
      return JSON.stringify({ __error: "extension did not call registerExtension()" });
    }
    var fn = extensionObject[name];
    if (typeof fn !== "function") {
      return JSON.stringify({ __error: "Function not registered: " + name });
    }
    var args;
    try {
      args = argsJson ? JSON.parse(argsJson) : [];
    } catch (e) {
      return JSON.stringify({ __error: "Invalid arguments: " + errorMessage(e) });
    }

    var result;
    try {
      result = fn.apply(null, args);
    } catch (e) {
      return JSON.stringify({ __error: errorMessage(e) });
    }

    var then = null;
    if (result !== null && (typeof result === "object" || typeof result === "function")) {
      try {
        then = result.then;
      } catch (e) {
        return JSON.stringify({ __error: errorMessage(e) });
      }
    }

    if (typeof then === "function") {
      // Async / Promise-returning methods are resolved by the host, which
      // pumps the QuickJS job queue. The stored promise always resolves to a
      // JSON envelope so rejections propagate as normal extension errors.
      try {
        var id = nextPendingCallId++;
        pendingCalls[id] = Promise.resolve(result).then(
          function (value) {
            try {
              return JSON.stringify({ __result: value === undefined ? null : value });
            } catch (e) {
              return JSON.stringify({
                __error: "Failed to serialize result: " + errorMessage(e)
              });
            }
          },
          function (reason) {
            return JSON.stringify({ __error: errorMessage(reason) });
          }
        );
        return JSON.stringify({ __pending: id });
      } catch (e) {
        return JSON.stringify({ __error: errorMessage(e) });
      }
    }

    try {
      return JSON.stringify(result === undefined ? null : result);
    } catch (e) {
      return JSON.stringify({ __error: errorMessage(e) });
    }
  };

  g.__takePendingCall = function (id) {
    var promise = pendingCalls[id];
    delete pendingCalls[id];
    return promise;
  };

  /* ------------------------------------------------------------------ */
  /* base64                                                              */
  /* ------------------------------------------------------------------ */
  var B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

  function bytesToB64(bytes) {
    var out = "";
    for (var i = 0; i < bytes.length; i += 3) {
      var b0 = bytes[i] & 0xff;
      var b1 = i + 1 < bytes.length ? bytes[i + 1] & 0xff : 0;
      var b2 = i + 2 < bytes.length ? bytes[i + 2] & 0xff : 0;
      out += B64.charAt(b0 >> 2);
      out += B64.charAt(((b0 & 3) << 4) | (b1 >> 4));
      out += i + 1 < bytes.length ? B64.charAt(((b1 & 15) << 2) | (b2 >> 6)) : "=";
      out += i + 2 < bytes.length ? B64.charAt(b2 & 63) : "=";
    }
    return out;
  }

  function b64ToBytes(text) {
    var clean = String(text || "").replace(/[^A-Za-z0-9+/=]/g, "");
    var out = [];
    for (var i = 0; i < clean.length; i += 4) {
      var n0 = B64.indexOf(clean.charAt(i));
      var n1 = B64.indexOf(clean.charAt(i + 1));
      var n2 = B64.indexOf(clean.charAt(i + 2));
      var n3 = B64.indexOf(clean.charAt(i + 3));
      out.push(((n0 << 2) | (n1 >> 4)) & 0xff);
      if (n2 >= 0 && clean.charAt(i + 2) !== "=") out.push(((n1 << 4) | (n2 >> 2)) & 0xff);
      if (n3 >= 0 && clean.charAt(i + 3) !== "=") out.push(((n2 << 6) | n3) & 0xff);
    }
    return out;
  }

  g.btoa = function (text) {
    var value = String(text);
    var bytes = [];
    for (var i = 0; i < value.length; i++) bytes.push(value.charCodeAt(i) & 0xff);
    return bytesToB64(bytes);
  };

  g.atob = function (text) {
    var bytes = b64ToBytes(text);
    var out = "";
    for (var i = 0; i < bytes.length; i++) out += String.fromCharCode(bytes[i]);
    return out;
  };

  /* ------------------------------------------------------------------ */
  /* UTF-8 TextEncoder / TextDecoder                                     */
  /* ------------------------------------------------------------------ */
  function utf8Encode(text) {
    var value = String(text);
    var bytes = [];
    for (var i = 0; i < value.length; i++) {
      var code = value.charCodeAt(i);
      if (code < 0x80) {
        bytes.push(code);
      } else if (code < 0x800) {
        bytes.push(0xc0 | (code >> 6), 0x80 | (code & 63));
      } else if (code < 0xd800 || code >= 0xe000) {
        bytes.push(0xe0 | (code >> 12), 0x80 | ((code >> 6) & 63), 0x80 | (code & 63));
      } else if (code >= 0xd800 && code <= 0xdbff && i + 1 < value.length) {
        var next = value.charCodeAt(i + 1);
        if (next >= 0xdc00 && next <= 0xdfff) {
          i++;
          var cp = 0x10000 + (((code & 0x3ff) << 10) | (next & 0x3ff));
          bytes.push(0xf0 | (cp >> 18), 0x80 | ((cp >> 12) & 63), 0x80 | ((cp >> 6) & 63), 0x80 | (cp & 63));
        } else {
          bytes.push(0xef, 0xbf, 0xbd);
        }
      } else {
        bytes.push(0xef, 0xbf, 0xbd);
      }
    }
    return bytes;
  }

  function utf8Decode(bytes) {
    var out = "";
    for (var i = 0; i < bytes.length; ) {
      var b0 = bytes[i++] & 0xff;
      if (b0 < 0x80) {
        out += String.fromCharCode(b0);
      } else if (b0 < 0xe0) {
        if (i >= bytes.length) break;
        out += String.fromCharCode(((b0 & 31) << 6) | (bytes[i++] & 63));
      } else if (b0 < 0xf0) {
        if (i + 1 >= bytes.length) break;
        out += String.fromCharCode(((b0 & 15) << 12) | ((bytes[i++] & 63) << 6) | (bytes[i++] & 63));
      } else {
        if (i + 2 >= bytes.length) break;
        var cp = ((b0 & 7) << 18) | ((bytes[i++] & 63) << 12) | ((bytes[i++] & 63) << 6) | (bytes[i++] & 63);
        cp -= 0x10000;
        out += String.fromCharCode(0xd800 + (cp >> 10), 0xdc00 + (cp & 0x3ff));
      }
    }
    return out;
  }

  if (typeof g.TextEncoder === "undefined") {
    g.TextEncoder = function () {};
    g.TextEncoder.prototype.encode = function (text) {
      return utf8Encode(text);
    };
  }
  if (typeof g.TextDecoder === "undefined") {
    g.TextDecoder = function () {};
    g.TextDecoder.prototype.decode = function (bytes) {
      return utf8Decode(bytes || []);
    };
  }

  /* ------------------------------------------------------------------ */
  /* URL / URLSearchParams                                               */
  /* ------------------------------------------------------------------ */
  function Params(init) {
    this._items = [];
    var text = String(init || "").replace(/^\?/, "");
    if (text) {
      var parts = text.split("&");
      for (var i = 0; i < parts.length; i++) {
        if (!parts[i]) continue;
        var eq = parts[i].indexOf("=");
        var rawKey = eq >= 0 ? parts[i].slice(0, eq) : parts[i];
        var rawVal = eq >= 0 ? parts[i].slice(eq + 1) : "";
        this._items.push([
          decodeURIComponent(rawKey.replace(/\+/g, " ")),
          decodeURIComponent(rawVal.replace(/\+/g, " "))
        ]);
      }
    }
  }
  Params.prototype.get = function (name) {
    for (var i = 0; i < this._items.length; i++) {
      if (this._items[i][0] === name) return this._items[i][1];
    }
    return null;
  };
  Params.prototype.set = function (name, value) {
    for (var i = 0; i < this._items.length; i++) {
      if (this._items[i][0] === name) {
        this._items[i][1] = String(value);
        return;
      }
    }
    this._items.push([String(name), String(value)]);
  };
  Params.prototype.append = function (name, value) {
    this._items.push([String(name), String(value)]);
  };
  Params.prototype.has = function (name) {
    return this.get(name) !== null;
  };
  Params.prototype.delete = function (name) {
    this._items = this._items.filter(function (entry) {
      return entry[0] !== name;
    });
  };
  Params.prototype.toString = function () {
    var out = [];
    for (var i = 0; i < this._items.length; i++) {
      out.push(encodeURIComponent(this._items[i][0]) + "=" + encodeURIComponent(this._items[i][1]));
    }
    return out.join("&");
  };
  g.URLSearchParams = g.URLSearchParams || Params;

  function SimpleURL(input, base) {
    var raw = String(input === undefined ? "" : input);
    if (base && !/^[a-z]+:\/\//i.test(raw)) {
      var baseUrl = base instanceof SimpleURL ? base : new SimpleURL(base);
      var origin = baseUrl.protocol + "//" + baseUrl.host;
      if (raw.charAt(0) === "/") raw = origin + raw;
      else raw = origin + baseUrl.pathname.replace(/[^/]*$/, "") + raw;
    }
    var match = raw.match(/^([a-z]+:)\/\/([^\/?#]*)([^?#]*)(\?[^#]*)?(#.*)?$/i);
    if (!match) throw new Error("Invalid URL: " + raw);
    this.href = raw;
    this.protocol = match[1];
    this.host = match[2];
    this.hostname = match[2].replace(/:\d+$/, "");
    this.pathname = match[3] || "/";
    this.search = match[4] || "";
    this.hash = match[5] || "";
    this.searchParams = new Params(this.search);
  }
  SimpleURL.prototype.toString = function () {
    return this.href;
  };
  g.URL = g.URL || SimpleURL;

  /* ------------------------------------------------------------------ */
  /* AbortController / AbortSignal (minimal polyfill)                    */
  /* ------------------------------------------------------------------ */
  function abortError(message) {
    var error = new Error(message || "The operation was aborted");
    error.name = "AbortError";
    return error;
  }

  function SimpleAbortSignal() {
    this.aborted = false;
    this.reason = undefined;
    this._listeners = [];
  }
  SimpleAbortSignal.prototype.addEventListener = function (type, listener) {
    if (type !== "abort" || typeof listener !== "function") return;
    if (this.aborted) {
      listener.call(this, { type: "abort", target: this });
    } else {
      this._listeners.push(listener);
    }
  };
  SimpleAbortSignal.prototype.removeEventListener = function (type, listener) {
    if (type !== "abort") return;
    this._listeners = this._listeners.filter(function (item) {
      return item !== listener;
    });
  };
  SimpleAbortSignal.prototype.throwIfAborted = function () {
    if (this.aborted) throw this.reason || abortError();
  };
  SimpleAbortSignal.prototype._trigger = function (reason) {
    if (this.aborted) return;
    this.aborted = true;
    this.reason = reason === undefined ? abortError() : reason;
    var listeners = this._listeners.slice();
    this._listeners = [];
    for (var i = 0; i < listeners.length; i++) {
      try {
        listeners[i].call(this, { type: "abort", target: this });
      } catch (e) {
        /* listener errors must not break abort() */
      }
    }
  };

  function SimpleAbortController() {
    this.signal = new SimpleAbortSignal();
  }
  SimpleAbortController.prototype.abort = function (reason) {
    this.signal._trigger(reason);
  };

  g.AbortSignal = g.AbortSignal || SimpleAbortSignal;
  g.AbortController = g.AbortController || SimpleAbortController;

  /* ------------------------------------------------------------------ */
  /* http / fetch                                                        */
  /* ------------------------------------------------------------------ */
  function nativeHttp(method, url, body, headers) {
    var payload = body === undefined || body === null
      ? null
      : (typeof body === "string" ? body : JSON.stringify(body));
    var result = parseNative(g.__native_http(method, String(url), payload, JSON.stringify(headers || {})));
    if (result.error) throw new Error(String(result.error));
    return result;
  }

  g.http = {
    request: function (url, options) {
      options = options || {};
      return nativeHttp(options.method || "GET", url, options.body, options.headers);
    },
    get: function (url, headers) {
      return nativeHttp("GET", url, null, headers);
    },
    post: function (url, body, headers) {
      return nativeHttp("POST", url, body, headers);
    },
    put: function (url, body, headers) {
      return nativeHttp("PUT", url, body, headers);
    },
    patch: function (url, body, headers) {
      return nativeHttp("PATCH", url, body, headers);
    },
    delete: function (url, headers) {
      return nativeHttp("DELETE", url, null, headers);
    },
    clearCookies: function () {
      g.__native_clear_cookies();
    }
  };

  g.fetch = function (url, options) {
    options = options || {};
    if (options.signal && options.signal.aborted) {
      throw abortError("The operation was aborted");
    }
    var response = nativeHttp(options.method || "GET", url, options.body, options.headers);
    return {
      ok: response.ok,
      status: response.statusCode,
      statusText: String(response.statusCode),
      url: String(url),
      headers: response.headers || {},
      text: function () {
        return response.body;
      },
      json: function () {
        return JSON.parse(response.body);
      },
      arrayBuffer: function () {
        return utf8Encode(response.body);
      }
    };
  };

  /* ------------------------------------------------------------------ */
  /* storage / credentials                                               */
  /* ------------------------------------------------------------------ */
  g.storage = {
    get: function (key) {
      var value = g.__native_storage("get", String(key), null);
      return value === null || value === undefined ? null : JSON.parse(value);
    },
    set: function (key, value) {
      g.__native_storage("set", String(key), JSON.stringify(value));
    },
    remove: function (key) {
      g.__native_storage("remove", String(key), null);
    }
  };

  g.credentials = {
    get: function (key) {
      var value = g.__native_credentials("get", String(key), null);
      return value === null || value === undefined ? null : JSON.parse(value);
    },
    set: function (key, value) {
      g.__native_credentials("set", String(key), JSON.stringify(value));
    },
    has: function (key) {
      return g.__native_credentials("has", String(key), null) === "true";
    },
    remove: function (key) {
      g.__native_credentials("remove", String(key), null);
    }
  };

  /* ------------------------------------------------------------------ */
  /* file                                                                */
  /* ------------------------------------------------------------------ */
  function nativeFile(op, path, data, onProgress) {
    var result = parseNative(
      g.__native_file(
        op,
        String(path),
        data === undefined ? null : data,
        typeof onProgress === "function" ? onProgress : null
      )
    );
    if (result.error) throw new Error(String(result.error));
    return result;
  }

  g.file = {
    download: function (url, outputPath, options) {
      options = options || {};
      var signal = options.signal || null;
      if (signal && signal.aborted) {
        throw abortError("download cancelled");
      }
      var userProgress = typeof options.onProgress === "function" ? options.onProgress : null;
      var callback = null;
      if (userProgress || signal) {
        callback = function (received, total) {
          if (signal && signal.aborted) return false;
          if (userProgress) {
            var outcome = userProgress(received, total);
            if (outcome === false) return false;
          }
          if (signal && signal.aborted) return false;
          return true;
        };
      }
      try {
        return nativeFile(
          "download",
          outputPath,
          JSON.stringify({ url: String(url), headers: options.headers || {} }),
          callback
        );
      } catch (e) {
        if (e && String(e.message || "").toLowerCase().indexOf("cancel") >= 0) {
          e.name = "AbortError";
        }
        throw e;
      }
    },
    exists: function (path) {
      return nativeFile("exists", path).exists === true;
    },
    read: function (path) {
      return nativeFile("read", path).data;
    },
    write: function (path, content) {
      nativeFile("write", path, String(content));
    },
    delete: function (path) {
      nativeFile("delete", path);
    }
  };

  /* ------------------------------------------------------------------ */
  /* log / console                                                       */
  /* ------------------------------------------------------------------ */
  g.log = {
    debug: function () {
      g.__native_log("debug", formatArgs(arguments));
    },
    info: function () {
      g.__native_log("info", formatArgs(arguments));
    },
    warn: function () {
      g.__native_log("warn", formatArgs(arguments));
    },
    error: function () {
      g.__native_log("error", formatArgs(arguments));
    }
  };

  g.console = g.console || {};
  g.console.debug = function () {
    g.__native_log("debug", formatArgs(arguments));
  };
  g.console.info = function () {
    g.__native_log("info", formatArgs(arguments));
  };
  g.console.log = function () {
    g.__native_log("info", formatArgs(arguments));
  };
  g.console.warn = function () {
    g.__native_log("warn", formatArgs(arguments));
  };
  g.console.error = function () {
    g.__native_log("error", formatArgs(arguments));
  };

  /* ------------------------------------------------------------------ */
  /* utils                                                               */
  /* ------------------------------------------------------------------ */
  g.utils = {
    parseJSON: function (text) {
      return JSON.parse(text);
    },
    stringifyJSON: function (value) {
      return JSON.stringify(value);
    },
    base64Encode: function (text) {
      return g.btoa(text);
    },
    base64Decode: function (text) {
      return g.atob(text);
    },
    md5: function (text) {
      return g.__native_crypto("md5", String(text), "");
    },
    sha256: function (text) {
      return g.__native_crypto("sha256", String(text), "");
    },
    hmacSHA256: function (message, key) {
      return g.__native_crypto("hmacSHA256", String(message), String(key));
    },
    hmacSHA256Base64: function (message, key) {
      return g.__native_crypto("hmacSHA256B64", String(message), String(key));
    },
    hmacSHA1: function (keyBytes, messageBytes) {
      var encoded = g.__native_crypto("hmacSHA1B64", bytesToB64(messageBytes), bytesToB64(keyBytes));
      return b64ToBytes(encoded);
    },
    encrypt: function () {
      return { success: false, error: "not supported" };
    },
    decrypt: function () {
      return { success: false, error: "not supported" };
    },
    generateKey: function () {
      return { success: false, error: "not supported" };
    }
  };

  /* ------------------------------------------------------------------ */
  /* gobackend                                                           */
  /* ------------------------------------------------------------------ */
  g.gobackend = {
    sanitizeFilename: function (name) {
      return g.__native_gobackend("sanitize", JSON.stringify([String(name)]));
    },
    buildFilename: function (template, metadata) {
      return g.__native_gobackend("buildFilename", JSON.stringify([String(template), metadata || {}]));
    },
    getLocalTime: function () {
      return parseNative(g.__native_gobackend("localTime", "[]"));
    },
    getAudioQuality: function () {
      return { error: "audio analysis is not available" };
    }
  };

  /* ------------------------------------------------------------------ */
  /* matching                                                            */
  /* ------------------------------------------------------------------ */
  function normalizeString(value) {
    return String(value || "")
      .toLowerCase()
      .replace(/\([^)]*\)|\[[^\]]*\]/g, " ")
      .replace(/\b(feat|ft|featuring|remaster(ed)?|version|edit|mix|live)\b\.?/g, " ")
      .replace(/[^a-z0-9]+/g, " ")
      .replace(/\s+/g, " ")
      .trim();
  }

  function levenshtein(a, b) {
    var rows = a.length + 1;
    var cols = b.length + 1;
    var prev = [];
    for (var j = 0; j < cols; j++) prev[j] = j;
    for (var i = 1; i < rows; i++) {
      var current = [i];
      for (var k = 1; k < cols; k++) {
        current[k] = Math.min(
          prev[k] + 1,
          current[k - 1] + 1,
          prev[k - 1] + (a.charAt(i - 1) === b.charAt(k - 1) ? 0 : 1)
        );
      }
      prev = current;
    }
    return prev[cols - 1];
  }

  g.matching = {
    normalizeString: normalizeString,
    compareStrings: function (a, b) {
      var x = normalizeString(a);
      var y = normalizeString(b);
      if (!x && !y) return 1;
      if (!x || !y) return 0;
      if (x === y) return 1;
      var distance = levenshtein(x, y);
      return Math.max(0, 1 - distance / Math.max(x.length, y.length));
    },
    compareDuration: function (a, b, toleranceMs) {
      return Math.abs((a || 0) - (b || 0)) <= (toleranceMs || 3000);
    }
  };

  /* ------------------------------------------------------------------ */
  /* auth                                                                */
  /* ------------------------------------------------------------------ */
  g.auth = {
    openAuthUrl: function (url, callbackUrl) {
      g.__native_auth("openUrl", JSON.stringify([String(url), String(callbackUrl || "")]));
    },
    getAuthCode: function () {
      var result = parseNative(g.__native_auth("getCode", "[]"));
      return result.code || "";
    },
    setAuthCode: function (value) {
      g.__native_auth("setCode", JSON.stringify([value || {}]));
    },
    isAuthenticated: function () {
      return parseNative(g.__native_auth("isAuthenticated", "[]")).value === true;
    },
    getTokens: function () {
      return parseNative(g.__native_auth("getTokens", "[]"));
    },
    clearAuth: function () {
      g.__native_auth("clear", "[]");
    },
    generatePKCE: function (length) {
      return parseNative(g.__native_auth("generatePKCE", JSON.stringify([length || 64])));
    },
    getPKCE: function () {
      return parseNative(g.__native_auth("getPKCE", "[]"));
    },
    startOAuthWithPKCE: function (config) {
      return parseNative(g.__native_auth("startOAuth", JSON.stringify([config || {}])));
    },
    exchangeCodeWithPKCE: function (config) {
      return parseNative(g.__native_auth("exchangeCode", JSON.stringify([config || {}])));
    }
  };

  /* ------------------------------------------------------------------ */
  /* ffmpeg                                                              */
  /* ------------------------------------------------------------------ */
  g.ffmpeg = {
    execute: function () {
      return { success: false, error: "ffmpeg is not available in this build" };
    },
    getInfo: function () {
      return { success: false, error: "ffmpeg is not available in this build" };
    },
    convert: function () {
      return { success: false, error: "ffmpeg is not available in this build" };
    }
  };
})(typeof globalThis !== "undefined" ? globalThis : this);
