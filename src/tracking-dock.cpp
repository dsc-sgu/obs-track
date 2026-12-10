#include "tracking-dock.hpp"
#include <obs-module.h>
#include <obs-frontend-api.h>
#include <QHideEvent>
#include <QEvent>
#include <QImage>
#include <QIcon>
#include <QLabel>
#include <QResizeEvent>
#include <QPixmap>
#include <QPointer>
#include <QScrollArea>
#include <QShowEvent>
#include <QSizePolicy>
#include <QTimer>
#include <QToolButton>
#include <QVBoxLayout>
#include <map>
#include <set>

namespace track_dock {
namespace {
// Keep the old ID so OBS can restore existing dock layouts.
constexpr char dock_id[] = "tracking-person-people-dock";
std::mutex registry_mutex;
std::map<obs_source_t *, std::weak_ptr<State>> registry;
QString text(const char *key) { return QString::fromUtf8(obs_module_text(key)); }

struct Entry { QString label; std::shared_ptr<State> state; bool enabled = false; };
struct Scan {
    std::vector<Entry> entries;
    std::set<obs_source_t *> visited;
};
void scan_source(obs_source_t *, Scan &);
bool collect_item(obs_scene_t *, obs_sceneitem_t *item, void *data)
{
    auto &items = *static_cast<std::vector<obs_source_t *> *>(data);
    if (auto *source = obs_source_get_ref(obs_sceneitem_get_source(item)))
        items.push_back(source);
    return true;
}
void scan_filter(obs_source_t *parent, obs_source_t *filter, void *data)
{
    auto &entry = *static_cast<Entry *>(data);
    // One section per source. Prefer the first enabled Tracking Person filter.
    if (entry.enabled)
        return;
    std::shared_ptr<State> state;
    {
        std::lock_guard<std::mutex> lock(registry_mutex);
        const auto it = registry.find(filter);
        if (it != registry.end()) state = it->second.lock();
    }
    if (!state)
        return;
    const bool enabled = obs_source_enabled(filter);
    if (!entry.state || enabled)
        entry = {QString::fromUtf8(obs_source_get_name(parent)), std::move(state), enabled};
}
void scan_source(obs_source_t *source, Scan &scan)
{
    if (!source || !scan.visited.insert(source).second)
        return;
    Entry entry;
    obs_source_enum_filters(source, scan_filter, &entry);
    if (entry.state)
        scan.entries.push_back(std::move(entry));
    if (auto *scene = obs_group_or_scene_from_source(source)) {
        // libobs enumerates in render order (bottom to top). The Sources dock
        // displays the reverse order, independently at each nesting level.
        std::vector<obs_source_t *> items;
        obs_scene_enum_items(scene, collect_item, &items);
        for (auto it = items.rbegin(); it != items.rend(); ++it) {
            scan_source(*it, scan);
            obs_source_release(*it);
        }
    }
}

// A width-driven grid with only a one-tile minimum width. Using a fixed-size
// QGridLayout here would keep its old column minimum and defeat shrink/reflow.
// This widget owns no video state; resize simply moves the existing buttons.
class TilePanel final : public QWidget {
    std::vector<QToolButton *> tiles_;
    void reflow()
    {
        const int columns = columns_for_width(width());
        for (int i = 0; i < int(tiles_.size()); ++i)
            tiles_[i]->move(tile_column(i, columns) * (tile_width + tile_gap),
                            tile_row(i, columns) * (tile_height + tile_gap));
        const int height = grid_height(int(tiles_.size()), columns);
        if (minimumHeight() != height || maximumHeight() != height)
            setFixedHeight(height);
    }
protected:
    void resizeEvent(QResizeEvent *event) override
    {
        QWidget::resizeEvent(event);
        if (event->size().width() != event->oldSize().width()) reflow();
    }
public:
    explicit TilePanel(QWidget *parent) : QWidget(parent)
    {
        setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Fixed);
        setMinimumWidth(tile_width);
        setFixedHeight(0);
    }
    const std::vector<QToolButton *> &tiles() const noexcept { return tiles_; }
    void clear()
    {
        for (auto *tile : tiles_) delete tile;
        tiles_.clear();
        reflow();
    }
    void append(QToolButton *tile)
    {
        tiles_.push_back(tile);
        tile->show();
        reflow();
    }
};

class SourceSection final : public QWidget {
    Entry entry_;
    QToolButton *header_;
    QWidget *body_;
    QLabel *status_;
    TilePanel *people_;

    static QIcon blank_icon()
    {
        QPixmap blank(icon_side, icon_side);
        blank.fill(Qt::transparent);
        return QIcon(blank);
    }
    bool active_ = false;
    bool watched_ = false;
    std::vector<uint64_t> ids_;
    uint64_t image_revision_ = UINT64_MAX;

    void clear_people()
    {
        people_->clear();
        people_->hide();
        ids_.clear();
        image_revision_ = UINT64_MAX;
    }
    void show_status(const QString &message)
    {
        if (status_->text() != message) status_->setText(message);
        status_->setVisible(!message.isEmpty());
    }
    void sync_watch()
    {
        const bool next = active_ && header_->isChecked() && entry_.enabled;
        if (next != watched_) {
            entry_.state->watch(next);
            watched_ = next;
            clear_people();
        }
    }
public:
    explicit SourceSection(Entry entry, QWidget *parent) : QWidget(parent), entry_(std::move(entry))
    {
        auto *layout = new QVBoxLayout(this);
        layout->setContentsMargins(0, 0, 0, 0);
        setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Fixed);
        header_ = new QToolButton(this);
        header_->setText(entry_.label);
        header_->setToolButtonStyle(Qt::ToolButtonTextBesideIcon);
        header_->setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Fixed);
        header_->setCheckable(true);
        header_->setChecked(false);
        header_->setArrowType(Qt::RightArrow);
        layout->addWidget(header_);
        body_ = new QWidget(this);
        auto *body_layout = new QVBoxLayout(body_);
        body_layout->setContentsMargins(4, 0, 0, 0);
        status_ = new QLabel(body_);
        status_->setWordWrap(true);
        body_layout->addWidget(status_);
        people_ = new TilePanel(body_);
        body_layout->addWidget(people_);
        layout->addWidget(body_);
        body_->hide();
        connect(header_, &QToolButton::toggled, this, [this](bool open) {
            header_->setArrowType(open ? Qt::DownArrow : Qt::RightArrow);
            body_->setVisible(open);
            sync_watch();
            refresh();
        });
    }
    ~SourceSection() override { if (watched_) entry_.state->watch(false); }
    const Entry &entry() const { return entry_; }
    void update_entry(const Entry &entry)
    {
        // A section is reused only for the same filter state.
        if (entry_.label != entry.label) header_->setText(entry.label);
        entry_ = entry;
        sync_watch();
    }
    void set_active(bool active)
    {
        active_ = active;
        if (!active && header_->isChecked()) header_->setChecked(false);
        sync_watch();
    }
    void refresh()
    {
        if (!active_ || !header_->isChecked()) return;
        if (!entry_.enabled) {
            clear_people();
            show_status(text("TrackDock.Disabled"));
            return;
        }
        const auto snap = entry_.state->read();
        if (!snap.updated || now_us() - snap.updated > stale_us) {
            clear_people();
            show_status(text("TrackDock.Waiting"));
            return;
        }
        show_status(snap.people.empty() ? text("TrackFilter.NoPersons") : QString());
        std::vector<uint64_t> ids;
        for (const auto &p : snap.people) ids.push_back(p.id);
        if (ids != ids_) {
            clear_people();
            ids_ = std::move(ids);
            for (size_t i = 0; i < ids_.size(); ++i) {
                const auto id = ids_[i];
                auto *tile = new QToolButton(people_);
                tile->setText(text("TrackFilter.PersonItem") +
                    QStringLiteral(" %1").arg(int(i + 1)));
                tile->setToolButtonStyle(Qt::ToolButtonTextUnderIcon);
                tile->setIconSize(QSize(icon_side, icon_side));
                tile->setIcon(blank_icon());
                tile->setCheckable(true);
                tile->setFixedSize(tile_width, tile_height);
                tile->setSizePolicy(QSizePolicy::Fixed, QSizePolicy::Fixed);
                connect(tile, &QToolButton::clicked, this, [this, id, tile] {
                    if (!watched_) return;
                    // Immediate visual feedback; the next snapshot confirms it.
                    for (auto *other : people_->tiles()) other->setChecked(other == tile);
                    entry_.state->requested.store(id);
                });
                people_->append(tile);
            }
        }
        if (image_revision_ != snap.image_revision) {
            image_revision_ = snap.image_revision;
            for (size_t i = 0; i < people_->tiles().size(); ++i) {
                auto *tile = people_->tiles()[i];
                tile->setIcon(blank_icon());
                if (!snap.images) continue;
                for (const auto &thumb : *snap.images)
                    if (thumb.id == ids_[i] && thumb.rgba.size() == thumb_width * thumb_height * 4) {
                        QImage img(thumb.rgba.data(), thumb_width, thumb_height,
                                   thumb_width * 4, QImage::Format_RGBA8888);
                        tile->setIcon(QIcon(QPixmap::fromImage(img.copy())));
                        break;
                    }
            }
        }
        // Selection changes do not regenerate or rebuild the portraits.
        for (size_t i = 0; i < people_->tiles().size(); ++i) {
            const bool active = ids_[i] == snap.selected;
            if (people_->tiles()[i]->isChecked() != active) people_->tiles()[i]->setChecked(active);
        }
        people_->setVisible(!ids_.empty());
    }
};

class Dock final : public QWidget {
    QLabel *empty_;
    QWidget *content_;
    QVBoxLayout *sections_layout_;
    QTimer timer_;
    std::vector<SourceSection *> sections_;
    uint64_t last_scan_ = 0;
    bool active_ = false;

    void scan()
    {
        Scan found;
        auto *scene = obs_frontend_preview_program_mode_active() ?
            obs_frontend_get_current_preview_scene() : obs_frontend_get_current_scene();
        if (scene) { scan_source(scene, found); obs_source_release(scene); }
        bool same_order = sections_.size() == found.entries.size();
        if (same_order)
            for (size_t i = 0; i < sections_.size(); ++i)
                if (sections_[i]->entry().state != found.entries[i].state) { same_order = false; break; }
        if (same_order) {
            for (size_t i = 0; i < sections_.size(); ++i) sections_[i]->update_entry(found.entries[i]);
            return;
        }
        // Retain expanded sections and their snapshots when another source changes.
        auto old = std::move(sections_);
        sections_.clear();
        for (auto *section : old) sections_layout_->removeWidget(section);
        for (const auto &entry : found.entries) {
            auto it = std::find_if(old.begin(), old.end(), [&](auto *section) {
                return section && section->entry().state == entry.state;
            });
            SourceSection *section;
            if (it != old.end()) {
                section = *it; *it = nullptr;
                section->update_entry(entry);
            } else {
                section = new SourceSection(entry, content_);
            }
            sections_.push_back(section);
            sections_layout_->insertWidget(int(sections_.size()) - 1, section);
            section->set_active(active_);
        }
        for (auto *section : old) delete section;
        empty_->setVisible(sections_.empty());
    }
    void refresh()
    {
        if (!active_ || !isVisible()) return;
        const auto now = now_us();
        if (!last_scan_ || now - last_scan_ >= 600000) { last_scan_ = now; scan(); }
        // This is a lightweight snapshot check, not a periodic portrait refresh.
        for (auto *section : sections_) section->refresh();
    }
protected:
    bool event(QEvent *e) override
    {
        if (e->type() == QEvent::Type(QEvent::User + QEvent::Close)) stop();
        return QWidget::event(e);
    }
    void showEvent(QShowEvent *e) override
    {
        QWidget::showEvent(e);
        active_ = true;
        last_scan_ = 0;
        for (auto *section : sections_) section->set_active(true);
        timer_.start();
        refresh();
    }
    void hideEvent(QHideEvent *e) override { stop(); QWidget::hideEvent(e); }
public:
    Dock()
    {
        auto *layout = new QVBoxLayout(this);
        layout->setContentsMargins(4, 4, 4, 4);
        empty_ = new QLabel(text("TrackDock.NoSources"), this);
        empty_->setWordWrap(true);
        layout->addWidget(empty_);
        auto *scroll = new QScrollArea(this);
        scroll->setWidgetResizable(true);
        // A very narrow dock may scroll horizontally; never squeeze the squares.
        scroll->setHorizontalScrollBarPolicy(Qt::ScrollBarAsNeeded);
        content_ = new QWidget(scroll);
        sections_layout_ = new QVBoxLayout(content_);
        sections_layout_->setContentsMargins(0, 0, 0, 0);
        sections_layout_->addStretch(1);
        scroll->setWidget(content_);
        layout->addWidget(scroll, 1);
        timer_.setInterval(200);
        connect(&timer_, &QTimer::timeout, this, [this] { refresh(); });
    }
    void stop()
    {
        timer_.stop();
        active_ = false;
        for (auto *section : sections_) section->set_active(false);
    }
};
QPointer<Dock> dock;
bool callback_registered = false;
void frontend_event(enum obs_frontend_event event, void *)
{
    if (event == OBS_FRONTEND_EVENT_EXIT && dock) dock->stop();
}
}
void register_filter(obs_source_t *source, const std::shared_ptr<State> &state)
{ std::lock_guard<std::mutex> l(registry_mutex); registry[source] = state; }
void unregister_filter(obs_source_t *source)
{ std::lock_guard<std::mutex> l(registry_mutex); registry.erase(source); }
void initialize()
{
    if (dock || !obs_frontend_get_main_window()) return;
    auto *widget = new Dock;
    if (!obs_frontend_add_dock_by_id(dock_id, obs_module_text("TrackDock.Title"), widget)) {
        delete widget;
        blog(LOG_WARNING, "[Tracking Person] cannot register people dock");
        return;
    }
    dock = widget;
    obs_frontend_add_event_callback(frontend_event, nullptr);
    callback_registered = true;
}
void shutdown()
{
    if (callback_registered) { obs_frontend_remove_event_callback(frontend_event, nullptr); callback_registered = false; }
    if (dock) { dock->stop(); obs_frontend_remove_dock(dock_id); dock = nullptr; }
}
}
