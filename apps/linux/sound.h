#pragma once
#include <QObject>
#include <condition_variable>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

// Plays the app's own short sounds and its three quiet loops. Talks to PipeWire or PulseAudio
// directly, found while running, so a desktop without sound still runs the app.
class Sound : public QObject {
    Q_OBJECT
    Q_PROPERTY(bool on READ on WRITE setOn NOTIFY onChanged)
public:
    explicit Sound(const QString &settings, QObject *parent = nullptr);
    ~Sound() override;
    bool on() const { return m_on; }
    void setOn(bool on);
    Q_INVOKABLE void play(const QString &name);
    /// How loud each loop should be, from 0 to 1. They glide there.
    Q_INVOKABLE void orbit(qreal light, qreal heavy);
    /// The layer that builds up during a longer transfer: how loud, and how far it has risen.
    Q_INVOKABLE void pull(qreal level, qreal rise);

signals:
    void onChanged();

private:
    using Clip = std::vector<float>;   // 48 kHz, left and right in turn
    struct Voice { const Clip *clip; size_t at; };
    static Clip load(const QString &name);
    void work();
    bool idle() const { return m_voices.empty() && m_want[0] <= 0 && m_want[1] <= 0 && m_want[2] <= 0; }

    QString m_file;
    bool m_on = true;
    std::unordered_map<std::string, Clip> m_clips;
    std::mutex m_lock;
    std::condition_variable m_wake;
    std::vector<Voice> m_voices;
    float m_want[3] = {0, 0, 0};
    float m_rise = 0;
    bool m_quit = false;
    std::thread m_thread;
};
