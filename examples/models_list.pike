#!/usr/bin/env pike


//! Models list example using the OpenAI fluent API.
//!
//! Retrieves the list of available models, sorts them alphabetically by ID,
//! and prints them in a formatted table.
//!
//! Run this script from the examples directory:
//!   pike -M.. models_list.pike

// API configuration constants.
// Change API_KEY to your OpenAI key (e.g., "sk-...") to use the official service.
constant API_KEY = "";

// Default base URL points to a local server.
// For OpenAI, use "https://api.openai.com".
constant API_BASE_URL = "http://127.0.0.1:8000";

int main() {
  werror("Initializing OpenAI client...\n");
  object ai = OpenAI.Client(API_KEY, API_BASE_URL);

  werror("Retrieving models list...\n");
  mixed err = catch {
    array(object) models = ai->models->list();

    if (!sizeof(models)) {
      write("No models found.\n");
      return 0;
    }

    // Sort models alphabetically by ID.
    array(string) ids = map(models, lambda(object m) { return m->id; });
    sort(ids, models);

    // Print table header.
    write("%-30s | %-20s | %-10s\n", "ID", "Owned By", "Created");
    write("%'-'70s\n", "");

    foreach (models, object m) {
      mapping t = localtime(m->created);
      string date_str = sprintf("%04d-%02d-%02d", 1900 + t->year, t->mon + 1, t->mday);
      write("%-30s | %-20s | %-10s\n", m->id, m->owned_by || "N/A", date_str);
    }
  };

  if (err) {
    werror("Error: %s\n", Error.mkerror(err)->message());
    return 1;
  }

  return 0;
}
