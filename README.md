# File Converter

A small app for Windows and Mac that converts images, audio and video. No installer, no Python.

**[Download for Windows or Mac](https://nickb926.github.io/file-converter/)**

Add or drop files, pick a format (type to search the list), press **Convert**. Originals are never changed or overwritten.

| | Opens | Saves as |
|---|---|---|
| Images | PNG, JPG, WebP, BMP, GIF, TIFF, ICO, HEIC, AVIF, camera RAW, PSD, TGA and more | PNG, JPG, BMP, GIF, TIFF, ICO, WebP\*, AVIF\* |
| Audio\* | MP3, WAV, FLAC, M4A, AAC, OGG, OPUS, WMA and more | MP3, WAV, FLAC, M4A, OGG, OPUS |
| Video\* | MP4, MKV, WebM, MOV, AVI, WMV and more | MP4, MKV, WebM, MOV, AVI, GIF, or any audio format |

\* Needs [ffmpeg](https://ffmpeg.org/download.html): either installed (on a Mac: `brew install ffmpeg-full`) or placed next to the app.
Some image types, such as HEIC and RAW, rely on the codecs in Windows or macOS, or on ffmpeg.

Good to know:

- Transparent pictures get a white background when saved as JPG or BMP.
- Photo metadata (date, location, camera) is not copied to converted images.
- Only the first page of a multi-page TIFF, and the first frame of an animation saved as a still format, is converted.

## Opening it the first time

The app isn't code-signed, so both systems warn about it once.

- **Windows:** click **More info**, then **Run anyway**.
- **Mac** (macOS 12 or later): unzip it and try to open it, then go to **System Settings > Privacy & Security** and click **Open Anyway**.

## Testing the Mac version without a Mac

See [samples/README.md](samples/README.md): GitHub runs the app on a real Mac and gives you screenshots and converted files.

## Command line

    FileConverter.exe --to png [--out folder] [--quality 90] file1.webp file2.jpg

On a Mac, use `"File Converter.app/Contents/MacOS/FileConverter"` with the same options.

## Build

- **Windows:** run `build.cmd`. It uses the C# compiler that comes with Windows, so there is nothing to install.
- **Mac:** run `bash mac/build.sh`. It needs Apple's command line tools (`xcode-select --install`).
