#!/usr/bin/env pike
//! OCR tool: rasterizes a PDF with ImageMagick and submits each page image
//! to an OpenAI-compatible OCR API using the OpenAI Pike module.
//!
//! Usage:
//!   pike -M. ocr.pike <path/to/document.pdf> [dpi] [max_tokens_per_page]
//!
//! Defaults:
//!   dpi         = 200
//!   max_tokens  = 4096

// ---------------------------------------------------------------------------
// Configuration
// ---------------------------------------------------------------------------

//! Base URL of the OpenAI-compatible API server (no trailing slash).
protected constant API_BASE_URL = "http://127.0.0.1:8000";

//! Model name to request.
protected constant MODEL_NAME = "chandra";

//! User prompt sent with each page image.
protected constant OCR_PROMPT = "OCR this image and return the result as markdown, not HTML.";

//! ImageMagick 7 executable.
protected constant MAGICK = "magick";

// ---------------------------------------------------------------------------
// ImageMagick helpers
// ---------------------------------------------------------------------------

//! Rasterize one page of a PDF to a JPEG file via ImageMagick.
int rasterize_page(string pdf_path, int page_index,
                   string out_path, int dpi) {
  string page_spec = pdf_path + "[" + page_index + "]";
  object proc = Process.create_process(
    ({ MAGICK, "-density", (string)dpi, page_spec,
       "-quality", "90", out_path }),
    ([])
  );
  int exit_code = proc->wait();
  if (exit_code != 0) {
    werror("magick failed for page %d (exit %d)\n", page_index, exit_code);
    return 0;
  }
  return 1;
}

//! Count the pages in a PDF using "magick identify".
int count_pages(string pdf_path) {
  Stdio.File pipe_read  = Stdio.File();
  Stdio.File pipe_write = pipe_read->pipe();

  object proc = Process.create_process(
    ({ MAGICK, "identify", "-format", "%n\n", pdf_path }),
    ([ "stdout": pipe_write ])
  );
  pipe_write->close();
  string out = pipe_read->read();
  pipe_read->close();
  proc->wait();

  array(string) lines = (out / "\n") - ({ "" });
  if (!sizeof(lines)) return 1;
  int n = (int)lines[0];
  return n > 0 ? n : 1;
}

// ---------------------------------------------------------------------------
// Entry point
// ---------------------------------------------------------------------------

int main(int argc, array(string) argv) {
  if (argc < 2) {
    werror("Usage: pike -M. ocr.pike <path/to/document.pdf> "
           "[dpi] [max_tokens_per_page]\n");
    return 1;
  }

  string pdf_path   = argv[1];
  int    dpi        = argc > 2 ? (int)argv[2] : 200;
  int    max_tokens = argc > 3 ? (int)argv[3] : 4096;

  if (!file_stat(pdf_path)) {
    werror("Error: file not found: %s\n", pdf_path);
    return 1;
  }

  // Instantiate the OpenAI client (no API key needed for local server).
  object ai = OpenAI.Client("", API_BASE_URL);

  werror("Counting pages in %s ...\n", pdf_path);
  int pages = count_pages(pdf_path);
  werror("%d page(s), DPI=%d, max_tokens=%d\n", pages, dpi, max_tokens);

  string tmp_dir = sprintf("/tmp/ocr_%d", getpid());
  mkdir(tmp_dir);

  array(string) all_text = ({});
  int errors = 0;

  for (int i = 0; i < pages; i++) {
    werror("Page %d/%d: rasterizing ...\n", i + 1, pages);

    string img_path = sprintf("%s/page_%04d.jpg", tmp_dir, i);
    if (!rasterize_page(pdf_path, i, img_path, dpi)) {
      errors++;
      all_text += ({ sprintf("[rasterize failed for page %d]", i + 1) });
      continue;
    }

    string img_data = Stdio.read_file(img_path);
    rm(img_path);

    if (!img_data) {
      werror("Error: could not read rendered image for page %d\n", i + 1);
      errors++;
      all_text += ({ sprintf("[read failed for page %d]", i + 1) });
      continue;
    }

    werror("Page %d/%d: sending %dKB to OCR model ...\n",
           i + 1, pages, sizeof(img_data) / 1024);

    OpenAI.ChatCompletion result;
    mixed err = catch {
      result = ai->chat->complete()
        ->model(MODEL_NAME)
        ->max_tokens(max_tokens)
        ->user_parts(({
          OpenAI.image_url_part(img_data, "image/jpeg"),
          OpenAI.text_part(OCR_PROMPT),
        }))
        ->send();
    };

    if (err) {
      werror("Error on page %d: %s\n",
             i + 1, Error.mkerror(err)->message());
      errors++;
      all_text += ({ sprintf("[OCR failed for page %d]", i + 1) });
      continue;
    }

    string text = result->first_content();
    if (pages > 1)
      all_text += ({ sprintf("--- Page %d ---\n%s", i + 1, text) });
    else
      all_text += ({ text });

    werror("Page %d/%d: done (%d chars).\n", i + 1, pages, sizeof(text));
  }

  rm(tmp_dir);
  write("%s\n", all_text * "\n\n");

  return errors > 0 ? 2 : 0;
}
