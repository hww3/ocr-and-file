#!/usr/bin/env pike


//! Chat vision example using the OpenAI fluent API.
//!
//! Accepts an image file path, detects its MIME type, and sends it
//! to the model with a prompt.
//!
//! Run this script from the examples directory:
//!   pike -M.. chat_vision.pike <path/to/image>

// API configuration constants.
// Change API_KEY to your OpenAI key (e.g., "sk-...") to use the official service.
constant API_KEY = "";

// Default base URL points to a local server.
// For OpenAI, use "https://api.openai.com".
constant API_BASE_URL = "http://127.0.0.1:8000";

// Model to use for vision completions.
constant CHAT_MODEL = "gpt-4o";

int main(int argc, array(string) argv) {
  if (argc < 2) {
    werror("Usage: pike -M.. chat_vision.pike <path/to/image>\n");
    return 1;
  }

  string file_path = argv[1];
  if (!file_stat(file_path)) {
    werror("Error: file not found: %s\n", file_path);
    return 1;
  }

  string ext = lower_case((file_path / ".")[-1]);
  string mime_type;
  switch (ext) {
    case "jpg":
    case "jpeg":
      mime_type = "image/jpeg";
      break;
    case "png":
      mime_type = "image/png";
      break;
    case "gif":
      mime_type = "image/gif";
      break;
    case "webp":
      mime_type = "image/webp";
      break;
    default:
      werror("Error: unsupported image extension: %s\n", ext);
      return 1;
  }

  werror("Reading image file %s...\n", file_path);
  string img_data = Stdio.read_file(file_path);
  if (!img_data) {
    werror("Error: could not read file: %s\n", file_path);
    return 1;
  }

  werror("Initializing OpenAI client...\n");
  object ai = OpenAI.Client(API_KEY, API_BASE_URL);

  werror("Sending vision request...\n");
  mixed err = catch {
    object r = ai->chat->complete()
      ->model(CHAT_MODEL)
      ->user_parts(({
        OpenAI.image_url_part(img_data, mime_type),
        OpenAI.text_part("Describe what you see in this image.")
      }))
      ->send();

    string text = r->first_content();
    write("%s\n", text);
  };

  if (err) {
    werror("Error: %s\n", Error.mkerror(err)->message());
    return 1;
  }

  return 0;
}
