# File Converter

A small Windows app that converts images, audio and video. One `.exe`, no installer, no Python.

Add or drop files, pick a format, press **Convert**. Originals are never changed or overwritten.

| | Opens | Saves as |
|---|---|---|
| Images | PNG, JPG, WebP, BMP, GIF, TIFF, ICO, HEIC, AVIF, camera RAW, PSD, TGA and more | PNG, JPG, BMP, GIF, TIFF, ICO, WebP\*, AVIF\* |
| Audio\* | MP3, WAV, FLAC, M4A, AAC, OGG, OPUS, WMA and more | MP3, WAV, FLAC, M4A, OGG, OPUS |
| Video\* | MP4, MKV, WebM, MOV, AVI, WMV and more | MP4, MKV, WebM, MOV, AVI, GIF, or any audio format |

\* Needs [ffmpeg](https://ffmpeg.org/download.html): either on your PATH or `ffmpeg.exe` placed next to the app.
Some image types, such as HEIC and RAW, rely on the codecs installed in Windows, or on ffmpeg.

Good to know:

- Transparent pictures get a white background when saved as JPG or BMP.
- Photo metadata (date, location, camera) is not copied to converted images.
- Only the first page of a multi-page TIFF, and the first frame of an animation saved as a still format, is converted.

## Command line

    FileConverter.exe --to png [--out folder] [--quality 90] file1.webp file2.jpg

## Build

Run `build.cmd`. It uses the C# compiler that comes with Windows, so there is nothing to install.
