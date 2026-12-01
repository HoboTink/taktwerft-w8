// Small, scale-independent moulded caps. All drawing happens on the editor thread.
// The studio key light is above and to the left of the panel.
#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <vector>

namespace keyFinish {

enum class Material {
    Rubber, RubberAlt, AmberRubber, MutedAmberRubber, Ivory, Honey,
    Selector, EngagedSelector, SwitchOff, SwitchOn
};

struct RGB { double r, g, b; };
struct Surface {
    RGB body;
    double grain, gloss, bevel, crown;
};

static double unit(double v) { return std::clamp(v, 0., 1.); }

static RGB between(RGB a, RGB b, double t) {
    return {a.r + (b.r-a.r)*t, a.g + (b.g-a.g)*t, a.b + (b.b-a.b)*t};
}

static Surface finish(Material material, int strength) {
    switch (material) {
        case Material::Rubber:     return {{50,55,57}, 3., .14, 2.65, .095};
        case Material::RubberAlt:  return {{43,48,51}, 3., .14, 2.65, .095};
        case Material::AmberRubber:
            return {between({150,80,38}, {251,163,67}, strength/15.), 2.5, .19, 2.65, .095};
        case Material::MutedAmberRubber:
            return {between({74,63,54}, {112,88,63}, strength/15.), 2.8, .14, 2.65, .095};
        case Material::Ivory:      return {{221,210,182}, 1.4, .54, 3.45, .12};
        case Material::Honey:      return {{231,170,85}, 1.35, .51, 3.45, .12};
        case Material::Selector:   return {{62,69,72}, 1.9, .32, 2.5, .085};
        case Material::EngagedSelector: return {{203,191,162}, 1.5, .42, 2.5, .085};
        case Material::SwitchOff:  return {{75,79,75}, 1.6, .39, 2.2, .14};
        case Material::SwitchOn:   return {{152,182,154}, 1.5, .44, 2.2, .14};
    }
    return {{90,92,90}, 2., .22, 2.5, .10};
}

// Signed distance and outward normal in the plane of a rounded rectangle.
struct Edge { double distance, nx, ny; };
static Edge edge(double x, double y, double halfW, double halfH, double radius) {
    double qx = std::abs(x) - (halfW-radius);
    double qy = std::abs(y) - (halfH-radius);
    double ox = std::max(qx, 0.), oy = std::max(qy, 0.);
    double corner = std::sqrt(ox*ox + oy*oy);
    double nx = corner > 0 ? ox/corner : double(qx >= qy);
    double ny = corner > 0 ? oy/corner : double(qy > qx);
    return {corner + std::min(std::max(qx,qy),0.) - radius,
            std::copysign(nx,x), std::copysign(ny,y)};
}

static double softBand(double x, double centre, double width) {
    double t = unit(1.-std::abs(x-centre)/width);
    return t*t*(3.-2.*t);
}

static double grainAt(unsigned x, unsigned y) {
    uint32_t n = x*0x165667b1u + y*0x9e3779b9u + 0x68bc21ebu;
    n ^= n >> 16; n *= 0x7feb352du; n ^= n >> 15;
    return ((n >> 8) & 65535u)/32767.5 - 1.;
}

static RGB litSurface(Surface s, Edge e, double ux, double uy, double grain, bool pressed) {
    // The fillet's normal rotates smoothly from the top plane to its wall.
    double slope = 1.-unit(-e.distance/s.bevel);
    double nx = slope*e.nx + ux*s.crown;
    double ny = slope*e.ny + uy*s.crown;
    double nz = std::sqrt(std::max(.025, 1.-slope*slope));
    double norm = std::sqrt(nx*nx + ny*ny + nz*nz);
    nx /= norm; ny /= norm; nz /= norm;
    double incidence = -.38*nx - .57*ny + .73*nz;
    double diffuse = .42 + .62*std::max(0.,incidence) + .12*nz;
    diffuse += .015*(1.-ux) - .014*uy;
    if (pressed) diffuse *= .945;

    // Two softbox reflections: a broad upper-left strip and a dim side card.
    double rx = 2.*nx*nz, ry = 2.*ny*nz;
    double broad = softBand(ry+.28*rx,-.46,.52);
    double strip = softBand(ry+.12*rx,-.86,.19);
    double card = softBand(rx-.11*ry,.79,.30);
    double spec = s.gloss*(34.*broad + 72.*strip + 17.*card)*(.45+.55*nz);
    double tint = grain*s.grain;
    return {s.body.r*diffuse + spec + tint, s.body.g*diffuse + spec + tint,
            s.body.b*diffuse + spec*1.035 + tint};
}

static NSImage *makeCap(NSSize size, int scale, Material material, bool pressed, int strength) {
    const int width = (int)std::ceil(size.width*scale);
    const int height = (int)std::ceil(size.height*scale);
    const double halfW = size.width*.5, halfH = size.height*.5;
    const bool isSwitch = material == Material::SwitchOn || material == Material::SwitchOff;
    const double outerRadius = isSwitch ? 3.1 : 4.0;
    const double radius = outerRadius-.50;
    const double travel = pressed ? 1.6 : 0.;
    const double capHW = halfW - 2.15, capHH = halfH - (pressed ? 3.1 : 3.45);
    if (capHW < radius || capHH < radius) return nil;
    Surface surface = finish(material,strength);
    std::vector<uint8_t> bitmap((size_t)width*height*4);

    for (int iy=0; iy<height; ++iy) {
        double y = (iy+.5)/scale-halfH;
        for (int ix=0; ix<width; ++ix) {
            double x = (ix+.5)/scale-halfW;
            Edge hole = edge(x,y,halfW-.5,halfH-.65,outerRadius);
            double coverage = unit(.5-hole.distance*scale);
            if (!coverage) continue;
            double noise = grainAt(ix,iy);
            // The punched hole has a fine bevel facing back towards the room.
            double lip = unit((hole.distance+1.1)*1.05);
            double value = 7. + lip*(32.+29.*hole.ny+13.*hole.nx);
            RGB color{value*.95,value,value*1.055};
            Edge skirt = edge(x-.35, y-.60, capHW+.2, halfH-2.05, radius+.2);
            if (skirt.distance < .5/scale) {
                double shade = .31 + .08*(1.-y/halfH);
                RGB wall{surface.body.r*shade, surface.body.g*shade, surface.body.b*shade};
                color = between(color,wall,unit(.5-skirt.distance*scale));
            }
            double fy = y+.9-travel;
            Edge top = edge(x+.17,fy,capHW,capHH,radius);
            double faceCoverage = unit(.5-top.distance*scale);
            if (faceCoverage > 0.) {
                RGB shaded = litSurface(surface,top,(x+.17)/capHW,fy/capHH,noise,pressed);
                color = between(color,shaded,faceCoverage);
            }
            auto *out = &bitmap[4*((size_t)iy*width+ix)];
            auto channel = [&](double c){ return (uint8_t)std::lround(std::clamp(c,0.,255.) * coverage); };
            out[0]=channel(color.r); out[1]=channel(color.g); out[2]=channel(color.b);
            out[3]=(uint8_t)std::lround(coverage*255.);
        }
    }
    CFDataRef data = CFDataCreate(nullptr,bitmap.data(),bitmap.size());
    CGDataProviderRef provider = CGDataProviderCreateWithCFData(data);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGImageRef bitmapImage = CGImageCreate(width,height,8,32,(size_t)width*4,space,
        kCGImageAlphaPremultipliedLast | (CGBitmapInfo)kCGBitmapByteOrder32Big,
        provider,nullptr,false,kCGRenderingIntentDefault);
    NSImage *image = [[NSImage alloc] initWithCGImage:bitmapImage size:size];
    CGImageRelease(bitmapImage); CGColorSpaceRelease(space);
    CGDataProviderRelease(provider); CFRelease(data);
    return image;
}

static void cap(NSRect rect, Material material, bool pressed, int velocity=127) {
    // Cache each mould, dye and pressed position. The play cursor is drawn
    // separately, so it never causes the physical surface to be regenerated.
    static NSCache<NSString *,NSImage *> *images = []{
        auto *cache = [[NSCache<NSString *,NSImage *> alloc] init];
        cache.totalCostLimit = 12*1024*1024;
        return cache;
    }();
    constexpr int scale=2;
    int strength = (material == Material::AmberRubber || material == Material::MutedAmberRubber)
        ? std::clamp((velocity*15+63)/127,0,15) : 0;
    NSString *key = [NSString stringWithFormat:@"%d/%d/%d/%.2f/%.2f",
        (int)material,(int)pressed,strength,rect.size.width,rect.size.height];
    NSImage *image = [images objectForKey:key];
    if (!image) {
        image = makeCap(rect.size,scale,material,pressed,strength);
        if (image) [images setObject:image forKey:key cost:(NSUInteger)(rect.size.width*rect.size.height*scale*scale*4)];
    }
    [image drawInRect:rect fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1
        respectFlipped:YES hints:nil];
}
} // namespace keyFinish
