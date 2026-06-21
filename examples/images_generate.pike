#!/usr/bin/env pike


//! Image generation example using the OpenAI fluent API.
//!
//! Run this script from the examples directory:
//!   pike -M.. images_generate.pike "A watercolor lighthouse"

constant API_KEY = "";
constant API_BASE_URL = "http://127.0.0.1:8000";
constant IMAGE_MODEL = "dall-e-3";

int main(int argc, array(string) argv) {
  if (argc < 2) {
    werror("Usage: pike -M.. images_generate.pike <prompt>\n");
    return 1;
  }

  OpenAI.Client ai = OpenAI.Client(API_KEY, API_BASE_URL);

  mixed err = catch {
    OpenAI.ImageResponse r = ai->images->generate()
      ->model(IMAGE_MODEL)
      ->prompt(argv[1])
      ->size("1024x1024")
      ->n(1)
      ->send();

    if (!sizeof(r->data)) {
      write("(no image results)\n");
      return 0;
    }

    write("%s\n", r->data[0]->url || "(no URL — b64 response)");
  };

  if (err) {
    werror("Error: %s\n", Error.mkerror(err)->message());
    return 1;
  }

  return 0;
}
