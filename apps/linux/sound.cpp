#include "sound.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QLibrary>
#include <QSettings>
#include <QtEndian>
#include <algorithm>
#include <chrono>
#include <cmath>

namespace {
constexpr int Rate = 48000, Frames = 480;
constexpr int LoopCount = 3;
constexpr const char *Loops[LoopCount] = {"orbit-light", "orbit-heavy", "pull"};
constexpr float LoopLevel[LoopCount] = {.17f, .20f, .20f}, ClipLevel = .62f;

// The few parts of PulseAudio's simple interface that are needed.
struct Spec { int format; quint32 rate; quint8 channels; };
struct Buffer { quint32 max, target, prebuffer, request, fragment; };
struct Pulse {
    void *(*open)(const char *, const char *, int, const char *, const char *, const Spec *, const void *, const Buffer *, int *);
    int (*write)(void *, const void *, size_t, int *);
    void (*close)(void *);
    Pulse() {
        QLibrary library(QStringLiteral("pulse-simple"), 0);
        open = reinterpret_cast<decltype(open)>(library.resolve("pa_simple_new"));
        write = reinterpret_cast<decltype(write)>(library.resolve("pa_simple_write"));
        close = reinterpret_cast<decltype(close)>(library.resolve("pa_simple_free"));
    }
    bool ready() const { return open && write && close; }
};
}

Sound::Sound(const QString &settings, QObject *parent) : QObject(parent), m_file(settings + "/window.ini") {
    if (QFile::exists(m_file)) m_on = QSettings(m_file, QSettings::IniFormat).value("sound", true).toBool();
    for (const char *name : {"orbit-light", "orbit-heavy", "pull", "send", "done", "back", "offer"}) m_clips[name] = load(name);
    m_thread = std::thread([this] { work(); });
}

Sound::~Sound() {
    { const std::lock_guard hold(m_lock); m_quit = true; }
    m_wake.notify_all();
    m_thread.join();
}

void Sound::setOn(bool on) {
    if (on == m_on) return;
    m_on = on;
    if (QFileInfo(m_file).dir().exists()) QSettings(m_file, QSettings::IniFormat).setValue("sound", on);
    if (!on) { const std::lock_guard hold(m_lock); m_voices.clear(); m_want[0] = m_want[1] = m_want[2] = 0; }
    emit onChanged();
}

void Sound::play(const QString &name) {
    const auto clip = m_clips.find(name.toStdString());
    if (!m_on || clip == m_clips.end() || clip->second.empty()) return;
    { const std::lock_guard hold(m_lock); if (m_voices.size() < 6) m_voices.push_back({&clip->second, 0}); }
    m_wake.notify_all();
}

void Sound::orbit(qreal light, qreal heavy) {
    { const std::lock_guard hold(m_lock); m_want[0] = m_on ? float(light) : 0; m_want[1] = m_on ? float(heavy) : 0; }
    m_wake.notify_all();
}

void Sound::pull(qreal level, qreal rise) {
    { const std::lock_guard hold(m_lock); m_want[2] = m_on ? float(level) : 0; if (level > 0) m_rise = float(rise); }
    m_wake.notify_all();
}

// Our own files only: 16-bit stereo, a plain 44-byte header, at 48 kHz or half of it.
Sound::Clip Sound::load(const QString &name) {
    QFile file(":/sounds/" + name + ".wav");
    if (!file.open(QIODevice::ReadOnly)) return {};
    const QByteArray data = file.readAll();
    if (data.size() < 48) return {};
    const bool half = qFromLittleEndian<quint32>(data.constData() + 24) * 2 == quint32(Rate);
    const size_t n = size_t(data.size() - 44) / 4;
    const auto sample = [&](size_t frame, int side) {
        return qFromLittleEndian<qint16>(data.constData() + 44 + (frame % n) * 4 + side * 2) / 32768.f;
    };
    Clip out;
    out.reserve(n * (half ? 4 : 2));
    for (size_t i = 0; i < n; ++i) {
        out.push_back(sample(i, 0)); out.push_back(sample(i, 1));
        if (half) { out.push_back((sample(i, 0) + sample(i + 1, 0)) / 2); out.push_back((sample(i, 1) + sample(i + 1, 1)) / 2); }
    }
    return out;
}

void Sound::work() {
    const Pulse pulse;
    if (!pulse.ready()) return;
    void *stream = nullptr;
    const Clip *loops[LoopCount];
    for (int k = 0; k < LoopCount; ++k) loops[k] = &m_clips[Loops[k]];
    double at[LoopCount] = {};         // in frames, as the build-up plays slower at first
    float level[LoopCount] = {}, rise = 0, block[Frames * 2];
    int quiet = 0;
    const float glide = 1 - std::exp(-1.f / (Rate * .55f));
    for (;;) {
        std::vector<Voice> voices;
        float want[LoopCount], risen;
        {
            std::unique_lock hold(m_lock);
            // After a second of silence the stream closes, so an idle app costs nothing.
            if (idle() && ++quiet > 100 && level[0] < 1e-4f && level[1] < 1e-4f && level[2] < 1e-4f) {
                if (stream) { pulse.close(stream); stream = nullptr; }
                m_wake.wait(hold, [this] { return m_quit || !idle(); });
            }
            if (!idle()) quiet = 0;
            if (m_quit) break;
            voices = m_voices;
            for (size_t i = m_voices.size(); i-- > 0;)
                if ((m_voices[i].at += Frames * 2) >= m_voices[i].clip->size()) m_voices.erase(m_voices.begin() + long(i));
            std::copy_n(m_want, LoopCount, want); risen = m_rise;
        }
        for (int i = 0; i < Frames * 2; i += 2) {
            float side[2] = {0, 0};
            if (level[2] < 1e-4f) rise = risen;    // silent, so it can start from the right note
            rise += (risen - rise) * glide;
            for (int k = 0; k < LoopCount; ++k) {
                level[k] += (want[k] - level[k]) * glide;
                if (level[k] < 1e-5f || loops[k]->empty()) continue;
                const Clip &loop = *loops[k];
                const size_t frames = loop.size() / 2, a = size_t(at[k]), b = a + 1 < frames ? a + 1 : 0;
                const float part = float(at[k] - double(a)), loud = level[k] * LoopLevel[k];
                for (int s = 0; s < 2; ++s) side[s] += (loop[a * 2 + s] + (loop[b * 2 + s] - loop[a * 2 + s]) * part) * loud;
                // From a fourth below up to its own pitch. Both belong to the same chord as the rest.
                if ((at[k] += k == 2 ? .75 + .25 * double(rise) : 1) >= double(frames)) at[k] -= double(frames);
            }
            for (const Voice &v : voices)
                if (v.at + size_t(i) + 1 < v.clip->size()) { side[0] += (*v.clip)[v.at + size_t(i)] * ClipLevel; side[1] += (*v.clip)[v.at + size_t(i) + 1] * ClipLevel; }
            block[i] = std::tanh(side[0]); block[i + 1] = std::tanh(side[1]);
        }
        if (!stream) {
            const Spec spec{5, Rate, 2};           // 32-bit float
            const quint32 each = 2 * sizeof(float), unset = quint32(-1);
            const Buffer buffer{unset, Rate / 20 * each, unset, unset, unset};
            stream = pulse.open(nullptr, "Tachyon", 1, nullptr, "Sounds", &spec, nullptr, &buffer, nullptr);
        }
        if (stream && pulse.write(stream, block, sizeof block, nullptr) < 0) { pulse.close(stream); stream = nullptr; }
        if (!stream) {
            // No sound right now. Try again in a while rather than at once.
            std::unique_lock hold(m_lock);
            m_voices.clear();
            m_wake.wait_for(hold, std::chrono::seconds(5), [this] { return m_quit; });
        }
    }
    if (stream) pulse.close(stream);
}
