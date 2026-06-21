//! OpenAI-compatible API client for Pike.
//!
//! Provides synchronous access to chat completions, embeddings, and model
//! listing via any OpenAI-compatible HTTP endpoint.
//!
//! @example
//! @code
//!   object client = OpenAI.Client("my-api-key");
//!
//!   // Chat completion:
//!   OpenAI.ChatCompletion result = client->chat->complete()
//!     ->model("gpt-4o")
//!     ->user("Hello!")
//!     ->send();
//!   write("%s\n", result->first_content());
//!
//!   // Embeddings:
//!   OpenAI.EmbeddingResponse emb = client->embeddings->embed()
//!     ->model("text-embedding-3-small")
//!     ->input("The quick brown fox")
//!     ->send();
//!
//!   // Models:
//!   array(OpenAI.Model) models = client->models->list();
//! @endcode

// ---------------------------------------------------------------------------
// Constants
// ---------------------------------------------------------------------------

//! Default base URL used when none is supplied to the Client constructor.
constant DEFAULT_BASE_URL = "https://api.openai.com";

// ---------------------------------------------------------------------------
// Content-part helpers
// ---------------------------------------------------------------------------

//! Build a plain-text content part mapping.
//!
//! @param text
//!   The text string.
mapping text_part(string text) {
  return ([ "type": "text", "text": text ]);
}

//! Build an @tt{image_url@} content part from raw image bytes.
//!
//! Base64-encodes @[image_data] and wraps it in a data URI, producing the
//! @expr{{"type":"image_url","image_url":{"url":"data:...;base64,...}}@}
//! structure expected by vision models.
//!
//! @param image_data
//!   Raw image bytes (JPEG, PNG, GIF, or WebP).
//! @param mime_type
//!   MIME type string, e.g. @expr{"image/jpeg"@}.
mapping image_url_part(string image_data, string mime_type) {
  string b64 = MIME.encode_base64(image_data, 1);
  return ([
    "type":      "image_url",
    "image_url": ([ "url": "data:" + mime_type + ";base64," + b64 ]),
  ]);
}

//! Build a user message with a plain string content.
//!
//! @param text
//!   Message text.
mapping user_message(string text) {
  return ([ "role": "user", "content": text ]);
}

//! Build a system message.
//!
//! @param text
//!   System prompt text.
mapping system_message(string text) {
  return ([ "role": "system", "content": text ]);
}

//! Build a user message whose content is an array of content parts.
//!
//! Useful for multimodal messages that combine text and images.
//!
//! @param parts
//!   Array of content part mappings, e.g. from @[text_part] and
//!   @[image_url_part].
mapping user_message_parts(array(mapping) parts) {
  return ([ "role": "user", "content": parts ]);
}

// ---------------------------------------------------------------------------
// Error
// ---------------------------------------------------------------------------

//! Thrown when the API returns a non-2xx status or an error object in the
//! response body.
class APIError {
  inherit Error.Generic;

  //! HTTP status code, or 0 if the error occurred before receiving a response.
  int status;

  //! Raw response body string, if available.
  string|void response_body;

  protected void create(string message, void|int http_status,
                        void|string body) {
    ::create(message);
    status        = http_status || 0;
    response_body = body;
  }
}

// ---------------------------------------------------------------------------
// Typed response objects
// ---------------------------------------------------------------------------

//! A function call within a tool call — name and raw JSON arguments string.
class FunctionCall {
  string name;
  string arguments;  // Raw JSON string from the API, NOT parsed

  void create(mapping m) {
    name = m->name || "";
    arguments = m->arguments || "";
  }
}

//! A single tool call returned by the model.
//! Note: the field is named @tt{func@} because @tt{function@} is a reserved
//! word in Pike; the wire-format key @tt{"function"@} is read in @[create].
class ToolCall {
  string id;
  string type;
  FunctionCall func;

  void create(mapping m) {
    id   = m->id   || "";
    type = m->type || "function";
    func = FunctionCall(m->function || ([]));
  }
}

class ChatMessage {
  string role;
  string content;
  array(ToolCall) tool_calls;

  void create(mapping m) {
    role       = m->role;
    content    = m->content || "";
    tool_calls = arrayp(m->tool_calls)
                 ? map(m->tool_calls, ToolCall)
                 : ({});
  }
}

class ChatChoice {
  int index;
  ChatMessage message;
  string finish_reason;

  void create(mapping m) {
    index = m->index || 0;
    message = ChatMessage(m->message || ([]));
    finish_reason = m->finish_reason || "";
  }
}

class CompletionUsage {
  int prompt_tokens;
  int completion_tokens;
  int total_tokens;

  void create(mapping m) {
    prompt_tokens = m->prompt_tokens || 0;
    completion_tokens = m->completion_tokens || 0;
    total_tokens = m->total_tokens || 0;
  }
}

class ChatCompletion {
  string id;
  string model;
  array(ChatChoice) choices;
  CompletionUsage usage;

  void create(mapping m) {
    id = m->id || "";
    model = m->model || "";
    choices = map(m->choices || ({}), ChatChoice);
    usage = CompletionUsage(m->usage || ([]));
  }

  //! Convenience: return the text of the first choice.
  string first_content() {
    return sizeof(choices) ? choices[0]->message->content : "";
  }

  //! Returns 1 if the first choice has a finish_reason of "tool_calls".
  int has_tool_calls() {
    return sizeof(choices) && choices[0]->finish_reason == "tool_calls";
  }
}

class Embedding {
  int index;
  array(float) embedding;

  void create(mapping m) {
    index = m->index || 0;
    embedding = m->embedding || ({});
  }
}

class EmbeddingUsage {
  int prompt_tokens;
  int total_tokens;

  void create(mapping m) {
    prompt_tokens = m->prompt_tokens || 0;
    total_tokens = m->total_tokens || 0;
  }
}

class EmbeddingResponse {
  array(Embedding) data;
  EmbeddingUsage usage;

  void create(mapping m) {
    data = map(m->data || ({}), Embedding);
    usage = EmbeddingUsage(m->usage || ([]));
  }
}

class Model {
  string id;
  int created;
  string owned_by;

  void create(mapping m) {
    id = m->id || "";
    created = m->created || 0;
    owned_by = m->owned_by || "";
  }
}

//! A single segment from a transcription (Whisper verbose_json format).
class TranscriptionSegment {
  int id;
  float start;
  float end;
  string text;

  void create(mapping m) {
    id    = m->id || 0;
    start = (float)(m->start || 0);
    end   = (float)(m->end || 0);
    text  = m->text || "";
  }
}

//! Response from POST /v1/audio/transcriptions or /v1/audio/translations.
class TranscriptionResponse {
  string text;
  string|void language;
  float|void duration;
  array(TranscriptionSegment)|void segments;

  void create(mapping m) {
    text     = m->text || "";
    language = m->language;
    duration = m->duration ? (float)m->duration : UNDEFINED;
    segments = m->segments
               ? map(m->segments, TranscriptionSegment)
               : UNDEFINED;
  }
}

//! Response from POST /v1/audio/speech — wraps raw audio bytes.
class SpeechResponse {
  string audio_data;

  void create(string data) { audio_data = data; }

  //! Write the audio data to @[path]. Returns 1 on success, 0 on failure.
  int save(string path) { return !!Stdio.write_file(path, audio_data); }
}

//! A single generated image result.
class ImageResult {
  string|void url;
  string|void b64_json;
  string|void revised_prompt;

  void create(mapping m) {
    url            = m->url;
    b64_json       = m->b64_json;
    revised_prompt = m->revised_prompt;
  }
}

//! Response from POST /v1/images/generations (and edits/variations).
class ImageResponse {
  int created;
  array(ImageResult) data;

  void create(mapping m) {
    created = m->created || 0;
    data    = map(m->data || ({}), ImageResult);
  }
}

//! Per-category flags and scores from a moderation result.
class ModerationCategories {
  mapping(string:int) flags;
  mapping(string:float) scores;

  void create(mapping m) {
    flags  = m->categories || ([]);
    scores = m->category_scores || ([]);
  }
}

//! A single moderation result entry.
class ModerationResult {
  int flagged;
  ModerationCategories categories;

  void create(mapping m) {
    flagged    = m->flagged ? 1 : 0;
    categories = ModerationCategories(m);
  }
}

//! Response from POST /v1/moderations.
class ModerationResponse {
  string id;
  string model;
  array(ModerationResult) results;

  void create(mapping m) {
    id      = m->id || "";
    model   = m->model || "";
    results = map(m->results || ({}), ModerationResult);
  }

  //! Convenience: returns 1 if any result is flagged.
  int is_flagged() {
    foreach (results, ModerationResult r)
      if (r->flagged) return 1;
    return 0;
  }
}

// ---------------------------------------------------------------------------
// Fluent request builders
// ---------------------------------------------------------------------------

class ChatRequest {
  protected object _client;
  protected mapping _params = ([]);
  protected array(mapping) _messages = ({});

  void create(object client_obj) { _client = client_obj; }

  this_program model(string m) {
    _params->model = m;
    return this;
  }

  this_program max_tokens(int n) {
    _params->max_tokens = n;
    return this;
  }

  this_program temperature(float t) {
    _params->temperature = t;
    return this;
  }

  this_program response_format(string type) {
    _params->response_format = ([ "type": type ]);
    return this;
  }

  this_program system(string text) {
    _messages += ({ system_message(text) });
    return this;
  }

  this_program user(string text) {
    _messages += ({ user_message(text) });
    return this;
  }

  this_program assistant(string text) {
    _messages += ({ ([ "role": "assistant", "content": text ]) });
    return this;
  }

  this_program user_parts(array(mapping) parts) {
    _messages += ({ user_message_parts(parts) });
    return this;
  }

  //! Set the tools (function definitions) available to the model.
  //! @param tool_defs
  //!   Array of tool definition mappings in OpenAI format.
  this_program tools(array(mapping) tool_defs) {
    _params->tools = tool_defs;
    return this;
  }

  //! Set tool_choice: @expr{"auto"@}, @expr{"none"@}, @expr{"required"@},
  //! or a specific tool mapping.
  this_program tool_choice(string|mapping choice) {
    _params->tool_choice = choice;
    return this;
  }

  //! Add a tool result message to the conversation.
  //! @param tool_call_id
  //!   The id from the corresponding @[ToolCall].
  //! @param content
  //!   The result string to send back to the model.
  this_program tool_result(string tool_call_id, string content) {
    _messages += ({ ([ "role":         "tool",
                       "tool_call_id": tool_call_id,
                       "content":      content ]) });
    return this;
  }

  //! Append a raw message mapping to the conversation.
  //! Useful for replaying assistant messages that include tool_calls.
  this_program add_message(mapping msg) {
    _messages += ({ msg });
    return this;
  }

  //! Send the request and return a ChatCompletion.
  //! @throws APIError
  ChatCompletion send() {
    mapping params = _params + ([ "messages": _messages ]);
    return ChatCompletion(_client->post("/v1/chat/completions", params));
  }
}

class EmbedRequest {
  protected object _client;
  protected mapping _params = ([]);

  void create(object client_obj) { _client = client_obj; }

  this_program model(string m) {
    _params->model = m;
    return this;
  }

  this_program input(string|array(string) i) {
    _params->input = i;
    return this;
  }

  this_program dimensions(int d) {
    _params->dimensions = d;
    return this;
  }

  //! Send the request and return an EmbeddingResponse.
  //! @throws APIError
  EmbeddingResponse send() {
    return EmbeddingResponse(_client->post("/v1/embeddings", _params));
  }
}

//! Fluent builder for POST /v1/audio/transcriptions and /v1/audio/translations.
class TranscribeRequest {
  protected object _client;
  protected mapping _params = ([]);
  protected string _file_data;
  protected string _filename;
  protected string _file_content_type = "audio/mpeg";
  protected string _endpoint = "/v1/audio/transcriptions";

  void create(object client_obj) { _client = client_obj; }

  this_program model(string m) {
    _params->model = m;
    return this;
  }

  this_program language(string l) {
    _params->language = l;
    return this;
  }

  this_program prompt(string p) {
    _params->prompt = p;
    return this;
  }

  this_program temperature(float t) {
    _params->temperature = t;
    return this;
  }

  this_program response_format(string f) {
    _params->response_format = f;
    return this;
  }

  this_program endpoint(string e) {
    _endpoint = e;
    return this;
  }

  //! Load audio from a file path.
  this_program file(string path) {
    _file_data = Stdio.read_file(path);
    if (!_file_data)
      error("Could not read file: %s\n", path);

    _filename = (path / "/")[-1];
    string ext = lower_case((_filename / ".")[-1]);
    _file_content_type = ([
      "mp3":  "audio/mpeg",
      "mp4":  "audio/mp4",
      "mpeg": "audio/mpeg",
      "mpga": "audio/mpeg",
      "m4a":  "audio/mp4",
      "wav":  "audio/wav",
      "webm": "audio/webm",
    ])[ext] || "audio/mpeg";
    return this;
  }

  //! Supply raw audio bytes directly.
  this_program file_data(string data, string filename,
                         void|string content_type) {
    _file_data         = data;
    _filename          = filename;
    _file_content_type = content_type || "audio/mpeg";
    return this;
  }

  //! Send the request and return a TranscriptionResponse.
  //! @throws APIError
  TranscriptionResponse send() {
    if (!_file_data)
      error("No audio file provided. Call ->file() or ->file_data() first.\n");

    array(mapping) fields = ({
      ([
        "name":         "file",
        "data":         _file_data,
        "filename":     _filename,
        "content_type": _file_content_type,
      ]),
      ([ "name": "model", "data": _params->model || "" ]),
    });

    foreach (({ "language", "prompt", "temperature", "response_format" }), string k) {
      if (zero_type(_params[k]))
        continue;
      fields += ({ ([
        "name": k,
        "data": k == "temperature"
                ? sprintf("%.2f", _params[k])
                : (string)_params[k],
      ]) });
    }

    return TranscriptionResponse(_client->post_multipart(_endpoint, fields));
  }
}

//! Fluent builder for POST /v1/audio/speech.
class SpeechRequest {
  protected object _client;
  protected mapping _params = ([ "voice": "alloy", "response_format": "mp3" ]);

  void create(object client_obj) { _client = client_obj; }

  this_program model(string m) {
    _params->model = m;
    return this;
  }

  this_program input(string text) {
    _params->input = text;
    return this;
  }

  this_program voice(string v) {
    _params->voice = v;
    return this;
  }

  this_program response_format(string f) {
    _params->response_format = f;
    return this;
  }

  this_program speed(float s) {
    _params->speed = s;
    return this;
  }

  //! Send the request and return a SpeechResponse containing raw audio bytes.
  //! @throws APIError
  SpeechResponse send() {
    return SpeechResponse(_client->post_raw("/v1/audio/speech", _params));
  }
}

//! Fluent builder for POST /v1/images/generations.
class ImageRequest {
  protected object _client;
  protected mapping _params = ([]);

  void create(object client_obj) { _client = client_obj; }

  this_program model(string m) {
    _params->model = m;
    return this;
  }

  this_program prompt(string p) {
    _params->prompt = p;
    return this;
  }

  this_program n(int count) {
    _params->n = count;
    return this;
  }

  this_program size(string s) {
    _params->size = s;
    return this;
  }

  this_program quality(string q) {
    _params->quality = q;
    return this;
  }

  this_program response_format(string f) {
    _params->response_format = f;
    return this;
  }

  this_program style(string s) {
    _params->style = s;
    return this;
  }

  //! Send the request and return an ImageResponse.
  //! @throws APIError
  ImageResponse send() {
    return ImageResponse(_client->post("/v1/images/generations", _params));
  }
}

//! Fluent builder for POST /v1/moderations.
class ModerateRequest {
  protected object _client;
  protected mapping _params = ([]);

  void create(object client_obj) { _client = client_obj; }

  this_program model(string m) {
    _params->model = m;
    return this;
  }

  this_program input(string|array(string) i) {
    _params->input = i;
    return this;
  }

  //! Send the request and return a ModerationResponse.
  //! @throws APIError
  ModerationResponse send() {
    return ModerationResponse(_client->post("/v1/moderations", _params));
  }
}

// ---------------------------------------------------------------------------
// Resource classes (internal)
// ---------------------------------------------------------------------------

class _Chat {
  protected object _client;

  void create(object c) { _client = c; }

  //! Return a new fluent ChatRequest builder.
  ChatRequest complete() { return ChatRequest(_client); }
}

class _Embeddings {
  protected object _client;

  void create(object c) { _client = c; }

  //! Return a new fluent EmbedRequest builder.
  EmbedRequest embed() { return EmbedRequest(_client); }
}

class _Audio {
  protected object _client;

  void create(object c) { _client = c; }

  //! Return a fluent builder for audio transcription.
  TranscribeRequest transcribe() { return TranscribeRequest(_client); }

  //! Return a fluent builder for audio translation.
  TranscribeRequest translate() {
    return TranscribeRequest(_client)->endpoint("/v1/audio/translations");
  }

  //! Return a fluent builder for text-to-speech.
  SpeechRequest speak() { return SpeechRequest(_client); }
}

class _Images {
  protected object _client;

  void create(object c) { _client = c; }

  //! Return a fluent builder for image generation.
  ImageRequest generate() { return ImageRequest(_client); }
}

class _Moderations {
  protected object _client;

  void create(object c) { _client = c; }

  //! Return a fluent builder for content moderation.
  ModerateRequest moderate() { return ModerateRequest(_client); }
}

class _Models {
  protected object _client;

  void create(object c) { _client = c; }

  array(Model) list() {
    mapping resp = _client->get("/v1/models");
    if (!mappingp(resp) || !arrayp(resp->data))
      throw(APIError("Unexpected /v1/models response: " +
                     Standards.JSON.encode(resp)));
    return map(resp->data, Model);
  }

  Model retrieve(string model_id) {
    return Model(_client->get("/v1/models/" + model_id));
  }
}

// ---------------------------------------------------------------------------
// Client
// ---------------------------------------------------------------------------

//! OpenAI-compatible API client.
//!
//! Instantiate once and reuse across calls. All network I/O is synchronous.
//!
//! Sub-resources:
//! @dl
//!   @item @tt{client->chat@}
//!     @[_Chat] — call @expr{client->chat->complete()->model("gpt-4o")->user("Hello")->send()@}
//!   @item @tt{client->embeddings@}
//!     @[_Embeddings] — call @expr{client->embeddings->embed()->model("text-embedding-3-small")->input("Hello")->send()@}
//!   @item @tt{client->models@}
//!     @[_Models] — call @expr{client->models->list()@} or
//!     @expr{client->models->retrieve(id)@}
//!   @item @tt{client->audio@}
//!     @[_Audio] — call @expr{client->audio->transcribe()->model("whisper-1")->file("clip.mp3")->send()@}
//!   @item @tt{client->images@}
//!     @[_Images] — call @expr{client->images->generate()->model("dall-e-3")->prompt("A sunset")->send()@}
//!   @item @tt{client->moderations@}
//!     @[_Moderations] — call @expr{client->moderations->moderate()->input("Hello")->send()@}
//! @enddl
//!
//! @example
//! @code
//!   // Public API:
//!   object ai = OpenAI.Client("sk-...");
//!
//!   // Local server, no auth:
//!   object ai = OpenAI.Client("", "http://127.0.0.1:8000");
//! @endcode
class Client {
  protected string api_key;
  protected string base_url;

  //! Chat completions sub-resource.
  object chat;

  //! Embeddings sub-resource.
  object embeddings;

  //! Models sub-resource.
  object models;

  //! Audio sub-resource (transcription, translation, TTS).
  object audio;

  //! Image generation sub-resource.
  object images;

  //! Content moderation sub-resource.
  object moderations;

  //! Create a new client.
  //!
  //! @param api_key
  //!   Bearer token for the Authorization header. Pass @expr{""@} if the
  //!   server does not require authentication.
  //! @param base_url
  //!   Base URL of the API server. Defaults to @[DEFAULT_BASE_URL].
  void create(string api_key, void|string|Standards.URI base_url) {
    this::api_key  = api_key;
    this::base_url = (string)((base_url && sizeof(base_url))
                     ? base_url : DEFAULT_BASE_URL);
    // Strip trailing slash for consistent path joining.
    if (sizeof(this::base_url) && this::base_url[-1] == '/')
      this::base_url = this::base_url[..<1];

    chat       = _Chat(this);
    embeddings = _Embeddings(this);
    models     = _Models(this);
    audio       = _Audio(this);
    images      = _Images(this);
    moderations = _Moderations(this);
  }

  // ---- HTTP primitives (used by resource classes) -------------------------

  //! POST a JSON payload to @[path] and return the decoded response.
  //!
  //! @throws APIError
  mixed post(string path, mapping payload) {
    return _request("POST", path, payload);
  }

  //! POST multipart/form-data to @[path] and return the decoded response.
  //!
  //! @[fields] is an array of mappings, each with: @tt{name}, @tt{data}, and
  //! optionally @tt{filename} and @tt{content_type}.
  //!
  //! @throws APIError
  mixed post_multipart(string path, array(mapping) fields) {
    array(object) parts = ({});
    foreach (fields, mapping f) {
      string disposition = "form-data; name=\"" + f->name + "\"";
      if (f->filename)
        disposition += "; filename=\"" + f->filename + "\"";
      mapping hdrs = ([ "content-disposition": disposition ]);
      if (f->content_type)
        hdrs["content-type"] = f->content_type;
      parts += ({ MIME.Message(f->data, hdrs, ({})) });
    }

    object envelope = MIME.Message("", ([ "content-type": "multipart/form-data" ]), ({}));
    envelope->body_parts = parts;
    string body = (string)envelope;
    string ct   = envelope->headers["content-type"];

    mapping(string:string) headers = ([
      "Accept":       "application/json",
      "Content-Type": ct,
    ]);
    if (sizeof(api_key))
      headers["Authorization"] = "Bearer " + api_key;

    Protocols.HTTP.Query q =
      Protocols.HTTP.do_method("POST", base_url + path, 0, headers, 0, body);
    if (!q)
      throw(APIError("Connection failed: " + base_url + path));
    return _handle_response(q);
  }

  //! POST JSON to @[path] and return the raw response bytes.
  //!
  //! Useful for binary responses such as TTS audio.
  //!
  //! @throws APIError
  string post_raw(string path, mapping payload) {
    mapping(string:string) headers = ([
      "Accept":       "*/*",
      "Content-Type": "application/json",
    ]);
    if (sizeof(api_key))
      headers["Authorization"] = "Bearer " + api_key;

    string body = Standards.JSON.encode(payload);
    Protocols.HTTP.Query q =
      Protocols.HTTP.do_method("POST", base_url + path, 0, headers, 0, body);
    if (!q)
      throw(APIError("Connection failed: " + base_url + path));
    if (q->status < 200 || q->status >= 300) {
      string resp = q->data();
      string msg  = _extract_error_message(resp)
                    || sprintf("HTTP %d %s", q->status, q->status_desc);
      throw(APIError(msg, q->status, resp));
    }
    return q->data();
  }

  //! GET @[path] and return the decoded response.
  //!
  //! @throws APIError
  mixed get(string path) {
    return _request("GET", path, 0);
  }

  // ---- private ------------------------------------------------------------

  protected mixed _request(string method, string api_path,
                            mapping|void payload) {
    string url = base_url + api_path;

    mapping(string:string) headers = ([
      "Accept": "application/json",
    ]);
    if (sizeof(api_key))
      headers["Authorization"] = "Bearer " + api_key;

    string body = "";
    if (payload) {
      headers["Content-Type"] = "application/json";
      body = Standards.JSON.encode(payload);
    }

    Protocols.HTTP.Query q =
      Protocols.HTTP.do_method(method, url, 0, headers, 0,
                               sizeof(body) ? body : UNDEFINED);

    if (!q)
      throw(APIError("Connection failed: " + url));

    return _handle_response(q);
  }

  protected mixed _handle_response(Protocols.HTTP.Query q) {
    if (q->status < 200 || q->status >= 300) {
      string resp = q->data();
      string msg  = _extract_error_message(resp)
                    || sprintf("HTTP %d %s", q->status, q->status_desc);
      throw(APIError(msg, q->status, resp));
    }

    string resp_body = q->data();
    mixed  decoded;
    mixed  parse_err = catch {
      decoded = Standards.JSON.decode(resp_body);
    };
    if (parse_err)
      throw(APIError("Failed to parse JSON response: " +
                     Error.mkerror(parse_err)->message(),
                     q->status, resp_body));

    // Surface API-level error objects even on 2xx (some servers do this).
    if (mappingp(decoded) && decoded->error) {
      mixed  e   = decoded->error;
      string msg = mappingp(e) && stringp(e->message)
                   ? e->message
                   : Standards.JSON.encode(e);
      throw(APIError("API error: " + msg, q->status, resp_body));
    }

    return decoded;
  }

  protected string|void _extract_error_message(string body) {
    if (!body || !sizeof(body)) return 0;
    catch {
      mixed d = Standards.JSON.decode(body);
      if (mappingp(d) && mappingp(d->error) && stringp(d->error->message))
        return d->error->message;
    };
    return 0;
  }
}

// ---------------------------------------------------------------------------
// Tool definition builder
// ---------------------------------------------------------------------------

//! Fluent builder for a single tool definition.
//!
//! Combines the OpenAI JSON Schema definition and the Pike callback in one
//! object. Pass instances to @[ToolRunner.add_tool].
//!
//! @example
//! @code
//!   OpenAI.ToolDefinition weather = OpenAI.ToolDefinition("get_weather")
//!     ->description("Get the current weather for a location.")
//!     ->param("location", "string", "City name, e.g. New York", 1)
//!     ->on_call(lambda(mapping args) {
//!         return sprintf("The weather in %s is 72°F and sunny.",
//!                        args->location || "unknown");
//!       });
//! @endcode
class ToolDefinition {
  protected string _name;
  protected string _description = "";
  protected mapping(string:mapping) _properties = ([]);
  protected array(string) _required = ({});
  protected function _callback;
  protected function _before_call;
  protected function _after_call;
  protected function _on_error;

  //! @param name
  //!   The function name sent to the model. Must be unique within a
  //!   @[ToolRunner] invocation.
  void create(string name) { _name = name; }

  //! Set the human-readable description of what this tool does.
  this_program description(string desc) {
    _description = desc;
    return this;
  }

  //! Add a parameter to this tool's JSON Schema.
  //!
  //! @param name
  //!   Parameter name.
  //! @param type
  //!   JSON Schema type: @expr{"string"@}, @expr{"integer"@},
  //!   @expr{"number"@}, @expr{"boolean"@}, @expr{"array"@},
  //!   @expr{"object"@}.
  //! @param desc
  //!   Human-readable description of the parameter.
  //! @param required
  //!   Pass 1 to mark this parameter as required (default: 0).
  this_program param(string name, string type, string desc,
                     void|int required) {
    _properties[name] = ([ "type": type, "description": desc ]);
    if (required)
      _required += ({ name });
    return this;
  }

  //! Set the Pike callback invoked when the model calls this tool.
  //!
  //! The callback receives a @expr{mapping@} of decoded argument values
  //! and must return a @expr{string@} result (or a mapping/array that
  //! will be JSON-encoded).
  //!
  //! @b{Error handling:@} If the tool cannot complete its work (e.g. a
  //! requested file does not exist, an argument is invalid, or an external
  //! call fails), return a plain error string rather than throwing. The
  //! model receives that string as the tool result and can respond
  //! gracefully — explaining the problem to the user or trying an
  //! alternative. Throwing is also safe: @[ToolRunner] wraps every
  //! callback in @expr{catch@} and converts uncaught errors into an error
  //! string automatically, but you lose control over the message the model
  //! sees. Prefer explicit returns for expected failure modes:
  //!
  //! @code
  //!   ->on_call(lambda(mapping args) {
  //!       if (!file_stat(args->path))
  //!         return sprintf("Error: file '%s' does not exist.", args->path);
  //!       return Stdio.read_file(args->path);
  //!     })
  //! @endcode
  this_program on_call(function cb) {
    _callback = cb;
    return this;
  }

  //! Set a lifecycle hook invoked before the tool callback is called.
  //!
  //! The hook receives the tool name (string) and parsed arguments (mapping).
  //! Return a string to veto the call (the string becomes the tool result,
  //! the callback is skipped, and @[after_call] does NOT fire). Return 0 to
  //! proceed normally.
  //!
  //! @note
  //!   Empty string @expr{""@} is truthy in Pike and counts as a veto.
  //! @note
  //!   Mutating the args mapping in place is intentional, allowing argument
  //!   sanitization before the callback runs.
  //!
  //! @seealso
  //!   @[after_call], @[on_error], @[ToolRunner.before_call]
  this_program before_call(function cb) {
    _before_call = cb;
    return this;
  }

  //! Set a lifecycle hook invoked after the tool callback returns.
  //!
  //! The hook receives the tool name (string), arguments (mapping), and
  //! result (string). Return a string to replace the result sent to the
  //! model; return 0 to keep the original result.
  //!
  //! Fires @[ToolDefinition] hooks first, then @[ToolRunner] hooks
  //! (inside-out order).
  //!
  //! @seealso
  //!   @[before_call], @[on_error], @[ToolRunner.after_call]
  this_program after_call(function cb) {
    _after_call = cb;
    return this;
  }

  //! Set a lifecycle hook invoked when the tool callback throws an error.
  //!
  //! The hook receives the tool name (string), arguments (mapping), and
  //! error object (mixed). Return a string to override the error message;
  //! return 0 to fall through to the next handler.
  //!
  //! Covers callback exceptions only (not unknown function or parse errors).
  //! Fires @[ToolDefinition] hooks first, then @[ToolRunner] hooks
  //! (inside-out order).
  //!
  //! @seealso
  //!   @[before_call], @[after_call], @[ToolRunner.on_error]
  this_program on_error(function cb) {
    _on_error = cb;
    return this;
  }

  //! Return the wire-format tool definition mapping expected by the API.
  mapping to_mapping() {
    return ([
      "type": "function",
      "function": ([
        "name":        _name,
        "description": _description,
        "parameters":  ([
          "type":       "object",
          "properties": _properties,
          "required":   _required,
        ]),
      ]),
    ]);
  }

  //! Return the tool name.
  string get_name() { return _name; }

  //! Return the callback function registered with @[on_call].
  function get_callback() { return _callback; }

  //! Return the before_call hook function.
  function get_before_call() { return _before_call; }

  //! Return the after_call hook function.
  function get_after_call() { return _after_call; }

  //! Return the on_error hook function.
  function get_on_error() { return _on_error; }
}

// ---------------------------------------------------------------------------
// Tool-calling dispatch loop
// ---------------------------------------------------------------------------

//! Synchronous tool-calling dispatch loop.
//!
//! Sends a chat completion request with tool definitions. If the model
//! returns tool_calls, invokes the registered Pike callbacks, sends
//! results back, and repeats until the model returns a normal text
//! response or max_iterations is reached.
//!
//! @example
//! @code
//!   mapping(string:function) cbs = ([
//!     "get_weather": lambda(mapping args) {
//!       return "72°F, sunny";
//!     },
//!   ]);
//!
//!   OpenAI.ChatCompletion result = OpenAI.ToolRunner(ai)
//!     ->model("gemma4")
//!     ->tools(tool_defs)
//!     ->callbacks(cbs)
//!     ->system("You are a helpful assistant.")
//!     ->user("What's the weather in NYC?")
//!     ->run();
//! @endcode
class ToolRunner {
  protected object _client;
  protected string _model;
  protected array(mapping) _tools = ({});
  protected mapping(string:function) _callbacks = ([]);
  protected array(mapping) _messages = ({});
  protected int _max_iterations = 10;
  protected mapping(string:ToolDefinition) _tool_defs = ([]);
  protected function _before_call;
  protected function _after_call;
  protected function _on_error;

  void create(object client_obj) { _client = client_obj; }

  this_program model(string m)  { _model = m; return this; }
  this_program tools(array(mapping) t) { _tools = t; return this; }
  this_program callbacks(mapping(string:function) c) { _callbacks = c; return this; }
  this_program max_iterations(int n) { _max_iterations = n; return this; }

  //! Set a global hook invoked before every tool callback.
  //!
  //! Fires before any per-tool @[ToolDefinition.before_call] hook.
  //! See @[ToolDefinition.before_call] for return-value semantics:
  //! return a @expr{string@} to veto the call, return @expr{0@} to proceed.
  //!
  //! @seealso
  //!   @[after_call], @[on_error], @[ToolDefinition.before_call]
  this_program before_call(function cb) {
    _before_call = cb;
    return this;
  }

  //! Set a global hook invoked after every tool callback returns.
  //!
  //! Fires after any per-tool @[ToolDefinition.after_call] hook
  //! (inside-out order). Return a @expr{string@} to replace the result;
  //! return @expr{0@} to keep the original.
  //!
  //! @seealso
  //!   @[before_call], @[on_error], @[ToolDefinition.after_call]
  this_program after_call(function cb) {
    _after_call = cb;
    return this;
  }

  //! Set a global hook invoked when a tool callback throws.
  //!
  //! Fires after any per-tool @[ToolDefinition.on_error] hook
  //! (inside-out order). Return a @expr{string@} to override the error
  //! message; return @expr{0@} to use the default error formatting.
  //!
  //! @seealso
  //!   @[before_call], @[after_call], @[ToolDefinition.on_error]
  this_program on_error(function cb) {
    _on_error = cb;
    return this;
  }

  //! Register a @[ToolDefinition], adding its schema to the tools list,
  //! its callback to the dispatch table, and retaining the object for
  //! per-tool lifecycle hook invocation during @[run].
  //!
  //! May be called multiple times to register several tools.
  //! Compatible with the existing @[tools] and @[callbacks] methods —
  //! both APIs can be mixed freely.
  this_program add_tool(ToolDefinition td) {
    _tools     += ({ td->to_mapping() });
    _callbacks += ([ td->get_name(): td->get_callback() ]);
    _tool_defs += ([ td->get_name(): td ]);
    return this;
  }

  this_program system(string text) {
    _messages += ({ system_message(text) });
    return this;
  }

  this_program user(string text) {
    _messages += ({ user_message(text) });
    return this;
  }

  //! Execute the tool-calling loop.
  //! Returns the final @[ChatCompletion] (with finish_reason != "tool_calls").
  ChatCompletion run() {
    for (int i = 0; i < _max_iterations; i++) {
      mapping payload = ([
        "model":    _model,
        "tools":    _tools,
        "messages": _messages,
      ]);
      ChatCompletion resp = ChatCompletion(_client->post("/v1/chat/completions", payload));

      if (!resp->has_tool_calls())
        return resp;

      // Replay the assistant message (with tool_calls) into history.
      ChatChoice choice = resp->choices[0];
      array(mapping) raw_tcs = ({});
      foreach (choice->message->tool_calls, ToolCall tc) {
        raw_tcs += ({ ([
          "id":       tc->id,
          "type":     tc->type,
          "function": ([ "name":      tc->func->name,
                         "arguments": tc->func->arguments ]),
        ]) });
      }
      _messages += ({ ([
        "role":       "assistant",
        "content":    choice->message->content,
        "tool_calls": raw_tcs,
      ]) });

      // Execute each tool call and append the result.
      foreach (choice->message->tool_calls, ToolCall tc) {
        string name = tc->func->name;
        string result_str;

        if (!_callbacks[name]) {
          result_str = "Error: unknown function '" + name + "'";
        } else {
          // Parse arguments.
          mapping args;
          mixed parse_err = catch {
            args = Standards.JSON.decode(tc->func->arguments);
          };
          if (parse_err || !mappingp(args)) {
            result_str = "Error: could not parse arguments: " + tc->func->arguments;
          } else {
            // Look up per-tool ToolDefinition (may be 0 for tools registered via callbacks()).
            ToolDefinition td = _tool_defs[name];

            // before_call hooks: Runner first (outside-in), then ToolDefinition.
            // A string return vetoes the call; after_call does NOT fire on veto.
            int vetoed = 0;
            if (_before_call) {
              mixed hook_err = catch {
                mixed r = _before_call(name, args);
                if (stringp(r)) { result_str = r; vetoed = 1; }
              };
            }
            if (!vetoed && td && td->get_before_call()) {
              mixed hook_err = catch {
                mixed r = td->get_before_call()(name, args);
                if (stringp(r)) { result_str = r; vetoed = 1; }
              };
            }

            if (!vetoed) {
              // Invoke the tool callback.
              mixed cb_err = catch {
                mixed ret = _callbacks[name](args);
                result_str = stringp(ret) ? ret : Standards.JSON.encode(ret);
              };

              if (cb_err) {
                // on_error hooks: ToolDefinition first (inside-out), then Runner.
                int handled = 0;
                if (td && td->get_on_error()) {
                  mixed hook_err = catch {
                    mixed r = td->get_on_error()(name, args, cb_err);
                    if (stringp(r)) { result_str = r; handled = 1; }
                  };
                }
                if (!handled && _on_error) {
                  mixed hook_err = catch {
                    mixed r = _on_error(name, args, cb_err);
                    if (stringp(r)) { result_str = r; handled = 1; }
                  };
                }
                if (!handled)
                  result_str = "Error: " + Error.mkerror(cb_err)->message();
              } else {
                // after_call hooks: ToolDefinition first (inside-out), then Runner.
                if (td && td->get_after_call()) {
                  mixed hook_err = catch {
                    mixed r = td->get_after_call()(name, args, result_str);
                    if (stringp(r)) result_str = r;
                  };
                }
                if (_after_call) {
                  mixed hook_err = catch {
                    mixed r = _after_call(name, args, result_str);
                    if (stringp(r)) result_str = r;
                  };
                }
              }
            }
          }
        }

        _messages += ({ ([
          "role":         "tool",
          "tool_call_id": tc->id,
          "content":      result_str,
        ]) });
      }
    }

    // Max iterations reached — make one final call without tools.
    mapping final_payload = ([
      "model":    _model,
      "messages": _messages,
    ]);
    return ChatCompletion(_client->post("/v1/chat/completions", final_payload));
  }
}
