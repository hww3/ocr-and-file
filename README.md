OCR and File

A tool to sort scanned documents such as bank statements and invoices into a date based folder structure. 

It does this by watching a directory for new PDF documents containing the scanned content. It performs OCR and then reads the resulting text to decide the sender, type of document and the appropriate month and year for the document. It then names the file and places it into a month and year based folder structure. The OCR and classification process use image and LLM models via an OpenAI compatible endpoint. This has been tested using local models hosted via oMLX. 

This is currently being used with Chandra and Gemma 4.