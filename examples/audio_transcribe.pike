#!/usr/bin/env pike


//! Audio transcription example using the OpenAI fluent API.
//!
//! Run this script from the examples directory:
//!   pike -M.. audio_transcribe.pike path/to/audio.mp3

constant API_KEY = "";
constant API_BASE_URL = "http://127.0.0.1:8000";
constant AUDIO_MODEL = "whisper-1";

int main(int argc, array(string) argv) {
  if (argc < 2) {
    werror("Usage: pike -M.. audio_transcribe.pike <audio-file>\n");
    return 1;
  }

  OpenAI.Client ai = OpenAI.Client(API_KEY, API_BASE_URL);

  mixed err = catch {
    OpenAI.TranscriptionResponse r = ai->audio->transcribe()
      ->model(AUDIO_MODEL)
      ->file(argv[1])
      ->send();
    write("%s\n", r->text);
  };

  if (err) {
    werror("Error: %s\n", Error.mkerror(err)->message());
    return 1;
  }

  return 0;
}
