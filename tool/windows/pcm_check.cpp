#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <io.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <shlwapi.h>
#include <vector>
#include <windows.h>
#include <wrl/client.h>
using Microsoft::WRL::ComPtr;
#define OK(expr)                                                               \
  do {                                                                         \
    HRESULT hr = (expr);                                                       \
    if (FAILED(hr)) {                                                          \
      fprintf(stderr, "Media Foundation line %d error %08lx\n", __LINE__,      \
              (unsigned long)hr);                                              \
      return 1;                                                                \
    }                                                                          \
  } while (false)
int decode() {
  _setmode(_fileno(stdin), _O_BINARY);
  std::vector<unsigned char> bytes;
  unsigned char buf[16384];
  while (auto n = fread(buf, 1, sizeof(buf), stdin))
    bytes.insert(bytes.end(), buf, buf + n);
  if (bytes.empty())
    return 2;

  ComPtr<IStream> stream;
  stream.Attach(
      SHCreateMemStream(bytes.data(), static_cast<UINT>(bytes.size())));
  if (!stream)
    return 3;
  ComPtr<IMFByteStream> bs;
  OK(MFCreateMFByteStreamOnStreamEx(stream.Get(), bs.GetAddressOf()));
  ComPtr<IMFSourceReader> reader;
  OK(MFCreateSourceReaderFromByteStream(bs.Get(), nullptr,
                                        reader.GetAddressOf()));
  DWORD audio = MF_SOURCE_READER_FIRST_AUDIO_STREAM;
  ComPtr<IMFMediaType> req, actual;
  OK(MFCreateMediaType(req.GetAddressOf()));
  OK(req->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Audio));
  OK(req->SetGUID(MF_MT_SUBTYPE, MFAudioFormat_PCM));
  OK(reader->SetCurrentMediaType(audio, nullptr, req.Get()));
  OK(reader->GetCurrentMediaType(audio, actual.GetAddressOf()));
  UINT32 rate, ch, bits, avg;
  OK(actual->GetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND, &rate));
  OK(actual->GetUINT32(MF_MT_AUDIO_NUM_CHANNELS, &ch));
  OK(actual->GetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE, &bits));
  OK(actual->GetUINT32(MF_MT_AUDIO_AVG_BYTES_PER_SECOND, &avg));
  if (bits != 16 || rate == 0 || avg == 0)
    return 6;
  unsigned long long total = 0;
  int peak = 0;
  for (;;) {
    DWORD flags = 0;
    ComPtr<IMFSample> frame;
    OK(reader->ReadSample(audio, 0, nullptr, &flags, nullptr,
                          frame.GetAddressOf()));
    if (flags & MF_SOURCE_READERF_ERROR)
      return 4;
    if (frame) {
      ComPtr<IMFMediaBuffer> block;
      OK(frame->ConvertToContiguousBuffer(block.GetAddressOf()));
      BYTE *data = nullptr;
      DWORD length = 0;
      OK(block->Lock(&data, nullptr, &length));
      for (DWORD i = 0; i + 1 < length; i += 2) {
        short sample;
        std::memcpy(&sample, data + i, sizeof(sample));
        peak = (std::max)(peak, abs((int)sample));
      }
      total += length;
      OK(block->Unlock());
    }
    if (flags & MF_SOURCE_READERF_ENDOFSTREAM)
      break;
  }
  printf("PCM decoded %.3f s, %u Hz, %u channels, %u bits, peak %d\n",
         avg ? double(total) / avg : 0., rate, ch, bits, peak);
  return total > avg && peak > 0 ? 0 : 5;
}

int main() {
  OK(CoInitializeEx(nullptr, COINIT_MULTITHREADED));
  OK(MFStartup(MF_VERSION));
  const int result = decode();
  MFShutdown();
  CoUninitialize();
  return result;
}
