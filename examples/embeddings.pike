#!/usr/bin/env pike


//! Embeddings example using the OpenAI fluent API.
//!
//! Generates embeddings for two strings and calculates their cosine similarity.
//!
//! Run this script from the examples directory:
//!   pike -M.. embeddings.pike

// API configuration constants.
// Change API_KEY to your OpenAI key (e.g., "sk-...") to use the official service.
constant API_KEY = "";

// Default base URL points to a local server.
// For OpenAI, use "https://api.openai.com".
constant API_BASE_URL = "http://127.0.0.1:8000";

// Model to use for embeddings.
constant EMBED_MODEL = "text-embedding-3-small";

//! Calculate the cosine similarity between two float vectors.
float cosine_similarity(array(float) a, array(float) b) {
  if (sizeof(a) != sizeof(b) || !sizeof(a)) return 0.0;
  float dot = 0.0;
  float norm_a = 0.0;
  float norm_b = 0.0;
  for (int i = 0; i < sizeof(a); i++) {
    dot += a[i] * b[i];
    norm_a += a[i] * a[i];
    norm_b += b[i] * b[i];
  }
  if (norm_a == 0.0 || norm_b == 0.0) return 0.0;
  return dot / (sqrt(norm_a) * sqrt(norm_b));
}

int main() {
  werror("Initializing OpenAI client...\n");
  object ai = OpenAI.Client(API_KEY, API_BASE_URL);

  string text1 = "The quick brown fox";
  string text2 = "A fast auburn canine";

  werror("Generating embeddings...\n");
  mixed err = catch {
    object r = ai->embeddings->embed()
      ->model(EMBED_MODEL)
      ->input(({ text1, text2 }))
      ->send();

    if (sizeof(r->data) < 2) {
      werror("Error: expected at least 2 embeddings in response.\n");
      return 1;
    }

    array(float) vec1 = r->data[0]->embedding;
    array(float) vec2 = r->data[1]->embedding;

    write("Text 1: '%s'\n", text1);
    write("Dimension: %d\n\n", sizeof(vec1));

    write("Text 2: '%s'\n", text2);
    write("Dimension: %d\n\n", sizeof(vec2));

    float similarity = cosine_similarity(vec1, vec2);
    write("Cosine Similarity: %.4f\n", similarity);
  };

  if (err) {
    werror("Error: %s\n", Error.mkerror(err)->message());
    return 1;
  }

  return 0;
}
