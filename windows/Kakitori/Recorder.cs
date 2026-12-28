using Kakitori.Core;
using NAudio.Wave;

namespace Kakitori;

/// <summary>既定のマイクで録音する。音声はメモリにだけ持つ</summary>
internal sealed class Recorder
{
    private WaveIn? input;
    private MemoryStream buffer = new();
    private TaskCompletionSource<Exception?> stopped = new();
    private volatile float level;

    /// <summary>届いた直近の音声の音量。小窓の波に使う</summary>
    public float Level => level;

    public void Start()
    {
        var device = new WaveIn { WaveFormat = new WaveFormat(Audio.SampleRate, 16, 1) };
        var data = new MemoryStream();
        var done = new TaskCompletionSource<Exception?>(TaskCreationOptions.RunContinuationsAsynchronously);
        device.DataAvailable += (_, e) =>
        {
            lock (data) data.Write(e.Buffer, 0, e.BytesRecorded);
            level = (float)Audio.Level(Audio.ToSamples(e.Buffer.AsSpan(0, e.BytesRecorded)));
        };
        device.RecordingStopped += (_, e) => done.TrySetResult(e.Exception);
        try
        {
            device.StartRecording();
        }
        catch
        {
            device.Dispose();
            throw;
        }
        level = 0;
        (input, buffer, stopped) = (device, data, done);
    }

    /// <summary>録音を止めずに、<paramref name="from"/> サンプル目から先を読む</summary>
    public float[] Read(int from)
    {
        lock (buffer)
        {
            var start = from * 2;
            if (start >= buffer.Length) return [];
            return Audio.ToSamples(buffer.GetBuffer().AsSpan(start, (int)buffer.Length - start));
        }
    }

    /// <summary>録音を止めて、最後のかたまりまで受け取ってから返す</summary>
    public async Task<float[]> StopAsync()
    {
        if (input is not { } device) return [];
        input = null;
        device.StopRecording();
        var error = await stopped.Task.WaitAsync(TimeSpan.FromSeconds(3));
        device.Dispose();
        if (error is not null) throw error;
        lock (buffer) return Audio.ToSamples(buffer.ToArray());
    }

    public void Cancel()
    {
        input?.Dispose();
        input = null;
        buffer = new MemoryStream();
    }
}
