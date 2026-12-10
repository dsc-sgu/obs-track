#include "dock-preview.hpp"
#include <iostream>
#define CHECK(x) do { if(!(x)) { std::cerr << "failed: " #x << '\n'; return 1; } } while(0)
int main() {
    using namespace track_dock;
    std::vector<uint8_t> pixels(16*8*4,255), other(16*8*4,17);
    TrackedPersonView a; a.id=1; a.visible=true; a.bbox_right=.5f;
    TrackedPersonView b=a; b.id=2; b.bbox_left=.5f; b.bbox_right=1;
    static_assert(thumb_width == 240 && thumb_height == 240);
    static_assert(icon_side == 64);
    static_assert(columns_for_width(1) == 1);
    static_assert(columns_for_width(163) == 1 && columns_for_width(164) == 2);
    static_assert(columns_for_width(248) == 3 && columns_for_width(247) == 2);
    static_assert(columns_for_width(416) == 5 && columns_for_width(500) == 6);
    static_assert(columns_for_width(2000) == 6);
    static_assert(tile_row(5, 3) == 1 && tile_column(5, 3) == 2);
    static_assert(tile_row(5, 6) == 0 && tile_column(5, 6) == 5);
    static_assert(grid_height(6, 3) == 184 && grid_height(3, 3) == 90);
    static_assert(grid_height(6, 6) == 90 && grid_height(6, 1) == 560);
    static_assert(grid_height(0, 3) == 0);
    // Every count and width: fixed-size cells fit when width permits, no
    // overlaps, incomplete rows never expand. A narrower viewport needs scroll.
    for (int width = 0; width <= 650; ++width) {
        const int cols = columns_for_width(width);
        for (int count = 0; count <= 6; ++count) {
            CHECK(grid_height(count, cols) == (count ? ((count + cols - 1) / cols) * 94 - 4 : 0));
            for (int i = 0; i < count; ++i) {
                CHECK(tile_column(i, cols) * 84 + 80 <= std::max(width, 80));
                CHECK(tile_row(i, cols) * 94 + 90 <= grid_height(count, cols));
            }
        }
    }
    // An ordinary landmark box starts below the scalp. Use a colored marker
    // above it and check that it survives in the square, with no transparent padding.
    TrackedPersonView portrait;
    portrait.bbox_left=.40f; portrait.bbox_right=.60f;
    portrait.bbox_top=.30f; portrait.bbox_bottom=.90f; portrait.head_y=.34f;
    constexpr int w=384, h=216;
    auto crop=thumbnail_crop(w,h,portrait);
    CHECK(crop.side>0 && crop.y < int(portrait.bbox_top*h));
    CHECK(crop.y <= 45 && crop.y + crop.side > 74);
    CHECK(crop.x>=0 && crop.y>=0 && crop.x+crop.side<=w && crop.y+crop.side<=h);
    std::vector<uint8_t> sample(w*h*4,255);
    for(int y=42;y<54;++y) for(int x=180;x<204;++x) {
        sample[(y*w+x)*4]=17;
    }
    auto photo=make_thumbnail(sample.data(),w*4,w,h,portrait);
    CHECK(photo.rgba.size()==thumb_width*thumb_height*4);
    bool found_head=false;
    for(size_t i=0;i<photo.rgba.size();i+=4) {
        CHECK(photo.rgba[i+3]==255);
        found_head=found_head || photo.rgba[i]==17;
    }
    CHECK(found_head);
    // Portrait input and people at the frame boundaries stay square and in bounds.
    portrait.bbox_left=0; portrait.bbox_right=.25f;
    portrait.bbox_top=.01f; portrait.bbox_bottom=.50f; portrait.head_y=.06f;
    crop=thumbnail_crop(216,384,portrait);
    CHECK(crop.x==0 && crop.y==0 && crop.side<=216);
    portrait.bbox_left=.80f; portrait.bbox_right=1;
    portrait.bbox_top=.75f; portrait.bbox_bottom=1; portrait.head_y=.85f;
    crop=thumbnail_crop(216,384,portrait);
    CHECK(crop.x+crop.side==216 && crop.y+crop.side<=384);
    CHECK(crop.y<=int(.85*384) && crop.y+crop.side>int(.85*384));
    // High-quality history keeps the original size below the cap and
    // preserves aspect ratio for wider frames. It never upscales the input.
    std::vector<uint8_t> large(960*540*4, 123);
    auto detailed = make_preview(large.data(),960*4,960,540,100);
    CHECK(detailed.width == 768 && detailed.height == 432);
    CHECK(detailed.rgba.size() == 768*432*4 && detailed.rgba.back() == 123);
    auto small = make_preview(sample.data(), w*4, w, h, 101);
    CHECK(small.width == w && small.height == h && small.rgba == sample);
    // Bilinear sampling: a two-pixel gradient must produce intermediate values.
    TrackedPersonView gradient;
    gradient.bbox_left=0; gradient.bbox_right=1;
    gradient.bbox_top=0; gradient.bbox_bottom=1;
    const uint8_t grad[] = {0,0,0,255,255,255,255,255,0,0,0,255,255,255,255,255};
    const auto blended = make_thumbnail(grad, 8, 2, 2, gradient);
    CHECK(blended.rgba.size() == thumb_width*thumb_height*4);
    CHECK(blended.rgba[0] == 0 && blended.rgba[(thumb_width-1)*4] == 255);
    CHECK(blended.rgba[(thumb_width/2)*4] > 100 && blended.rgba[(thumb_width/2)*4] < 155);
    State state; state.watch(true);
    state.remember(pixels.data(),64,16,8,1,1000000);
    state.remember(other.data(),64,16,8,2,1000001);
    state.publish({a,b},1,1000002,1);
    auto snap=state.read(); CHECK(snap.images && snap.images->size()==2);
    CHECK((*snap.images)[0].rgba.size()==thumb_width*thumb_height*4);
    // A matched timestamp must use the white frame, not the later dark one.
    CHECK((*snap.images)[0].rgba[((thumb_height/2)*thumb_width+thumb_width/2)*4]==255);
    auto revision=snap.image_revision;
    state.remember(other.data(),64,16,8,3,1100000);
    state.publish({a,b},2,1100001,3);
    CHECK(state.read().image_revision==revision && state.read().selected==2);
    // Stable membership must keep the original images even many seconds later.
    state.remember(other.data(),64,16,8,31,9000000);
    state.publish({a,b},2,9000001,31);
    CHECK(state.read().image_revision==revision);
    CHECK((*state.read().images)[0].rgba[((thumb_height/2)*thumb_width+thumb_width/2)*4]==255);
    // Replacement with unchanged count still must refresh identities and pictures.
    TrackedPersonView c=b; c.id=3;
    state.remember(other.data(),64,16,8,32,9000002);
    state.publish({a,c},3,9000003,32);
    snap=state.read(); CHECK(snap.images && snap.images->size()==2);
    CHECK((*snap.images)[1].id==3 && snap.selected==3);
    CHECK((*snap.images)[0].rgba[((thumb_height/2)*thumb_width+thumb_width/2)*4]==17);
    // Restore b and test loss of one person without a matching frame.
    state.remember(pixels.data(),64,16,8,33,9000004);
    state.publish({a,b},2,9000005,33);
    state.publish({b},2,9000006,34);
    snap=state.read(); CHECK(snap.people.size()==1 && snap.selected==2 && snap.images->size()==1);
    CHECK((*snap.images)[0].id==2);
    state.remember(other.data(),64,16,8,35,9000007);
    state.publish({b},2,9000008,35);
    CHECK((*state.read().images)[0].rgba[((thumb_height/2)*thumb_width+thumb_width/2)*4]==17);
    // Independent source sections, and no work while collapsed.
    State second;
    second.remember(pixels.data(),64,16,8,1,1);
    second.publish({a},1,2,1);
    CHECK(!second.read().updated && !second.read().images);
    second.watch(true);
    second.remember(pixels.data(),64,16,8,2,2);
    second.publish({a},1,3,2);
    CHECK(second.read().selected==1 && state.read().selected==2);
    auto second_revision=second.read().image_revision;
    second.publish({},0,4,3);
    CHECK(second.read().people.empty() && !second.read().images);
    CHECK(second.read().image_revision!=second_revision && state.read().images);
    state.requested.store(2);
    state.watch(false); state.remember(pixels.data(),64,16,8,6,1500000); CHECK(!state.read().images);
    CHECK(state.requested.exchange(0)==2);
    state.watch(true); state.publish({},0,1600000,6); CHECK(state.read().people.empty());
    CHECK(make_thumbnail(nullptr,64,16,8,a).rgba.empty());
    a.bbox_left=0.8f; a.bbox_right=0.1f; CHECK(make_thumbnail(pixels.data(),64,16,8,a).rgba.empty());
    auto frame=make_preview(pixels.data(),64,16,8,8); CHECK(frame.width==16 && frame.height==8);
    state.reset(); CHECK(!state.read().updated);
    // Evicted frames are never replaced with an unrelated frame.
    for(uint64_t i=10;i<30;++i) state.remember(pixels.data(),64,16,8,i,2000000+i);
    state.publish({b},2,2000100,10); CHECK(!state.read().images);
    state.publish({b},2,2000200,29); CHECK(state.read().images && state.read().images->size()==1);
    return 0;
}
