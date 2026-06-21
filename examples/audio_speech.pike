#!/usr/bin/env pike


//! Text-to-speech example using the OpenAI fluent API.
//!
//! Run this script from the examples directory:
//!   pike -M.. audio_speech.pike "Hello world" [output.mp3]

constant API_KEY = "";
constant API_BASE_URL = "http://127.0.0.1:8000";
constant TTS_MODEL = "tts-1";

int main(int argc, array(string) argv) {
  if (argc < 2) {
    werror("Usage: pike -M.. audio_speech.pike <text> [output-file]\n");
    return 1;
  }

  string text = argv[1];
  string output_path = argc > 2 ? argv[2] : "speech.mp3";
  OpenAI.Client ai = OpenAI.Client(API_KEY, API_BASE_URL);

  mixed err = catch {
    OpenAI.SpeechResponse r = ai->audio->speak()
      ->model(TTS_MODEL)
      ->input(text)
      ->voice("alloy")
      ->send();

    if (!r->save(output_path))
      error("Failed to write file: %s\n", output_path);
    werror("Saved speech audio to %s\n", output_path);
  };

  if (err) {
    werror("Error: %s\n", Error.mkerror(err)->message());
    return 1;
  }

  return 0;
}
