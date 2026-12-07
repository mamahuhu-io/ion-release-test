// Windows D3D11 composition surface, DirectWrite fallback and color glyphs.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <d3d11.h>
#include <dxgi1_3.h>
#include <d2d1_1.h>
#include <dwrite.h>
#include <dwrite_1.h>
#include <string>
#include <cmath>
#include <cstdint>
#include <new>
struct PanelNative : IUnknown { virtual HRESULT STDMETHODCALLTYPE SetSwapChain(IDXGISwapChain *) = 0; };
static const GUID panel_iid={0x63aad0b8,0x7c24,0x40ff,{0x85,0xa8,0x64,0x0d,0x94,0x4c,0xc3,0x25}};
template<class T> static void drop(T *&p) { if(p){p->Release();p=nullptr;} }
static constexpr float content_inset=4.f;
extern "C" __declspec(dllexport) float ion_renderer_content_inset(){return content_inset;}
struct Cell { uint32_t x,y,width,fg,bg,flags,offset,length; };
struct Renderer {
 PanelNative *panel=nullptr; ID3D11Device *device=nullptr; ID3D11DeviceContext *dc=nullptr;
 IDXGISwapChain2 *swap=nullptr; ID2D1Device *d2=nullptr; ID2D1DeviceContext *draw=nullptr;
 IDWriteFactory *write=nullptr; IDWriteTextFormat *formats[4]={}; ID2D1SolidColorBrush *brush=nullptr;
 float width=0,height=0,scale=0,cell_width=10,cell_height=22; uint32_t cursor_style=0; uint32_t cursor=0xd8dee9,cursor_foreground=0; bool block_cursor=false,attached=false;
 ~Renderer(){if(panel&&attached)panel->SetSwapChain(nullptr);if(draw)draw->SetTarget(nullptr);drop(brush);for(auto &f:formats)drop(f);drop(write);drop(draw);drop(d2);drop(swap);if(dc){dc->ClearState();dc->Flush();}drop(dc);drop(device);drop(panel);}
};
static D2D1_COLOR_F color(uint32_t c){return D2D1::ColorF((c>>16&255)/255.f,(c>>8&255)/255.f,(c&255)/255.f);}
extern "C" __declspec(dllexport) void ion_renderer_destroy(Renderer *r){delete r;}
extern "C" __declspec(dllexport) HRESULT ion_renderer_create(IUnknown *panel,Renderer **out){
 if(!panel||!out)return E_INVALIDARG;*out=nullptr;
 auto r=new(std::nothrow) Renderer;if(!r)return E_OUTOFMEMORY;
 IDXGIDevice *dx=nullptr;IDXGIAdapter *adapter=nullptr;IDXGIFactory2 *factory=nullptr;ID2D1Factory1 *d2factory=nullptr;
 HRESULT hr;
#define TRY(e) do{hr=(e);if(FAILED(hr))goto done;}while(0)
 TRY(panel->QueryInterface(panel_iid,reinterpret_cast<void**>(&r->panel)));
 TRY(D3D11CreateDevice(nullptr,D3D_DRIVER_TYPE_HARDWARE,nullptr,D3D11_CREATE_DEVICE_BGRA_SUPPORT,nullptr,0,D3D11_SDK_VERSION,&r->device,nullptr,&r->dc));
 TRY(r->device->QueryInterface(IID_IDXGIDevice,reinterpret_cast<void**>(&dx)));
 TRY(dx->GetAdapter(&adapter));TRY(adapter->GetParent(IID_IDXGIFactory2,reinterpret_cast<void**>(&factory)));
 {DXGI_SWAP_CHAIN_DESC1 d={};d.Width=64;d.Height=64;d.Format=DXGI_FORMAT_B8G8R8A8_UNORM;d.SampleDesc.Count=1;d.BufferUsage=DXGI_USAGE_RENDER_TARGET_OUTPUT;d.BufferCount=2;d.Scaling=DXGI_SCALING_STRETCH;d.SwapEffect=DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL;d.AlphaMode=DXGI_ALPHA_MODE_PREMULTIPLIED;
 IDXGISwapChain1 *s=nullptr;hr=factory->CreateSwapChainForComposition(r->device,&d,nullptr,&s);if(SUCCEEDED(hr))hr=s->QueryInterface(IID_IDXGISwapChain2,reinterpret_cast<void**>(&r->swap));drop(s);if(FAILED(hr))goto done;}
 TRY(D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED,__uuidof(ID2D1Factory1),nullptr,reinterpret_cast<void**>(&d2factory)));
 TRY(d2factory->CreateDevice(dx,&r->d2));TRY(r->d2->CreateDeviceContext(D2D1_DEVICE_CONTEXT_OPTIONS_NONE,&r->draw));
 TRY(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED,__uuidof(IDWriteFactory),reinterpret_cast<IUnknown**>(&r->write)));
 for(int i=0;i<4;i++){TRY(r->write->CreateTextFormat(L"Consolas",nullptr,(i&1)?DWRITE_FONT_WEIGHT_BOLD:DWRITE_FONT_WEIGHT_NORMAL,(i&2)?DWRITE_FONT_STYLE_ITALIC:DWRITE_FONT_STYLE_NORMAL,DWRITE_FONT_STRETCH_NORMAL,16,L"zh-CN",&r->formats[i]));r->formats[i]->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);}
 TRY(r->draw->CreateSolidColorBrush(D2D1::ColorF(1,1,1),&r->brush));*out=r;r=nullptr;
 done:drop(d2factory);drop(factory);drop(adapter);drop(dx);delete r;return hr;
}
// All configuration is applied on the UI thread. Failed font creation leaves the old format intact.
extern "C" __declspec(dllexport) HRESULT ion_renderer_configure(Renderer *r,const wchar_t *font,float size,float width,float height,uint32_t cursor){
 if(!r||!font||wcslen(font)>64||!std::isfinite(size)||size<10||size>32||!std::isfinite(width)||!std::isfinite(height)||width<4||height<10||width>64||height>96)return E_INVALIDARG;
 IDWriteFontCollection *collection=nullptr;UINT32 index=0;BOOL exists=FALSE;
 HRESULT hr=r->write->GetSystemFontCollection(&collection);
 if(SUCCEEDED(hr))hr=collection->FindFamilyName(font,&index,&exists);drop(collection);
 if(FAILED(hr))return hr;if(!exists)return HRESULT_FROM_WIN32(ERROR_NOT_FOUND);
 IDWriteTextFormat *formats[4]={};
 for(int i=0;i<4;i++){
 hr=r->write->CreateTextFormat(font,nullptr,(i&1)?DWRITE_FONT_WEIGHT_BOLD:DWRITE_FONT_WEIGHT_NORMAL,(i&2)?DWRITE_FONT_STYLE_ITALIC:DWRITE_FONT_STYLE_NORMAL,DWRITE_FONT_STRETCH_NORMAL,size,L"zh-CN",&formats[i]);
 if(FAILED(hr)){for(auto &f:formats)drop(f);return hr;}formats[i]->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
 }
 // Validate actual rasterization before replacing a working font configuration.
 ID2D1Bitmap1 *probe=nullptr;ID2D1Image *previous=nullptr;
 auto props=D2D1::BitmapProperties1(D2D1_BITMAP_OPTIONS_TARGET,D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM,D2D1_ALPHA_MODE_PREMULTIPLIED),96,96);
 hr=r->draw->CreateBitmap(D2D1::SizeU(128,64),nullptr,0,&props,&probe);
 if(SUCCEEDED(hr)){
 r->draw->GetTarget(&previous);r->draw->SetTarget(probe);r->draw->BeginDraw();r->draw->Clear(D2D1::ColorF(0,0));
 r->draw->DrawText(L"Aa\u4e2d\u6587",4,formats[0],D2D1::RectF(0,0,128,64),r->brush,D2D1_DRAW_TEXT_OPTIONS_CLIP);
 hr=r->draw->EndDraw();r->draw->SetTarget(previous);drop(previous);drop(probe);
 }
 if(FAILED(hr)){for(auto &f:formats)drop(f);return hr;}
 for(int i=0;i<4;i++){drop(r->formats[i]);r->formats[i]=formats[i];}
 r->cell_width=width;r->cell_height=height;r->cursor=cursor;return S_OK;
}
extern "C" __declspec(dllexport) HRESULT ion_renderer_resize(Renderer *r,float width,float height,float scale){
 if(!r||!std::isfinite(width)||!std::isfinite(height)||!std::isfinite(scale)||width<32||height<32||scale<.5f||scale>8||width*scale>8192||height*scale>8192)return E_INVALIDARG;
 if(r->width==width&&r->height==height&&r->scale==scale)return S_OK;
 r->draw->SetTarget(nullptr);r->dc->Flush();
 HRESULT hr=r->swap->ResizeBuffers(2,UINT(std::ceil(width*scale)),UINT(std::ceil(height*scale)),DXGI_FORMAT_UNKNOWN,0);if(FAILED(hr))return hr;
 IDXGISurface *s=nullptr;ID2D1Bitmap1 *b=nullptr;
 hr=r->swap->GetBuffer(0,IID_IDXGISurface,reinterpret_cast<void**>(&s));
 auto props=D2D1::BitmapProperties1(D2D1_BITMAP_OPTIONS_TARGET|D2D1_BITMAP_OPTIONS_CANNOT_DRAW,D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM,D2D1_ALPHA_MODE_PREMULTIPLIED),96*scale,96*scale);
 if(SUCCEEDED(hr))hr=r->draw->CreateBitmapFromDxgiSurface(s,&props,&b);
 if(SUCCEEDED(hr)){r->draw->SetTarget(b);r->draw->SetDpi(96*scale,96*scale);DXGI_MATRIX_3X2_F m={1/scale,0,0,1/scale,0,0};hr=r->swap->SetMatrixTransform(&m);}
 drop(b);drop(s);if(SUCCEEDED(hr)){r->width=width;r->height=height;r->scale=scale;}return hr;
}
extern "C" __declspec(dllexport) HRESULT ion_renderer_draw(Renderer *r,const Cell *cells,uint32_t count,const wchar_t *text,uint32_t text_len,uint32_t background,int32_t cursor_x,int32_t cursor_y){
 if(!r||(!cells&&count)||(!text&&text_len)||!r->scale||count>100000)return E_INVALIDARG;
 for(uint32_t i=0;i<count;i++)if(cells[i].offset>text_len||cells[i].length>text_len-cells[i].offset)return E_INVALIDARG;
 r->draw->BeginDraw();r->draw->Clear(color(background));
 for(uint32_t i=0;i<count;i++){const auto &c=cells[i];float x=content_inset+c.x*r->cell_width,y=content_inset+c.y*r->cell_height;auto rect=D2D1::RectF(x,y,x+c.width*r->cell_width,y+r->cell_height);
 r->brush->SetColor(color(c.bg));r->draw->FillRectangle(rect,r->brush);
 r->brush->SetColor(color(c.fg));r->draw->PushAxisAlignedClip(rect,D2D1_ANTIALIAS_MODE_ALIASED);
 // DirectWrite system fallback supplies CJK and Segoe UI Emoji, while the VT grid owns widths.
 r->draw->DrawText(text+c.offset,c.length,r->formats[c.flags&3],rect,r->brush,static_cast<D2D1_DRAW_TEXT_OPTIONS>(D2D1_DRAW_TEXT_OPTIONS_CLIP|4));
 if(c.flags&4)r->draw->DrawLine(D2D1::Point2F(x,y+r->cell_height-2),D2D1::Point2F(rect.right,y+r->cell_height-2),r->brush,1);
 if(c.flags&8)r->draw->DrawLine(D2D1::Point2F(x,y+r->cell_height/2),D2D1::Point2F(rect.right,y+r->cell_height/2),r->brush,1);
 r->draw->PopAxisAlignedClip();}
 if(cursor_x>=0&&cursor_y>=0){
  const Cell *under=nullptr;for(uint32_t i=0;i<count;i++)if(cells[i].x==static_cast<uint32_t>(cursor_x)&&cells[i].y==static_cast<uint32_t>(cursor_y)){under=&cells[i];break;}
  float x=content_inset+cursor_x*r->cell_width,y=content_inset+cursor_y*r->cell_height;auto rect=D2D1::RectF(x,y,x+(under?under->width:1)*r->cell_width,y+r->cell_height);r->brush->SetColor(color(r->cursor));
  if(r->cursor_style==1){rect.right=rect.left+2.f;r->draw->FillRectangle(rect,r->brush);}
  else if(r->cursor_style==2){rect.top=rect.bottom-2.f;r->draw->FillRectangle(rect,r->brush);}
  else if(r->cursor_style==3){r->draw->DrawRectangle(rect,r->brush,1.f);}
  else if(r->block_cursor){r->draw->FillRectangle(rect,r->brush);if(under){r->brush->SetColor(color(r->cursor_foreground));r->draw->DrawText(text+under->offset,under->length,r->formats[under->flags&3],rect,r->brush,static_cast<D2D1_DRAW_TEXT_OPTIONS>(D2D1_DRAW_TEXT_OPTIONS_CLIP|4));}}
  else r->draw->DrawRectangle(rect,r->brush,1);
 }
 HRESULT hr=r->draw->EndDraw();if(FAILED(hr))return hr;
 hr=r->swap->Present(1,0);if(FAILED(hr))return hr;
 // Publish only initialized pixels. Theme-colored XAML remains underneath until this frame exists.
 if(!r->attached){hr=r->panel->SetSwapChain(r->swap);if(SUCCEEDED(hr))r->attached=true;}
 return hr;
}

extern "C" __declspec(dllexport) HRESULT ion_renderer_draw_theme(Renderer *r,const Cell *cells,uint32_t count,const wchar_t *text,uint32_t text_len,uint32_t background,int32_t cursor_x,int32_t cursor_y,uint32_t cursor_background,uint32_t cursor_foreground){
 if(!r||cursor_background>0xffffff||cursor_foreground>0xffffff)return E_INVALIDARG;
 r->cursor=cursor_background;r->cursor_foreground=cursor_foreground;r->block_cursor=true;
 HRESULT result=ion_renderer_draw(r,cells,count,text,text_len,background,cursor_x,cursor_y);r->block_cursor=false;return result;
}

extern "C" __declspec(dllexport) void ion_renderer_cursor_style(Renderer *r,uint32_t style){if(r&&style<=3)r->cursor_style=style;}
extern "C" __declspec(dllexport) HRESULT ion_renderer_fonts(wchar_t *buffer,uint32_t capacity){
 if(!buffer||capacity==0)return E_INVALIDARG;buffer[0]=0;
 IDWriteFactory *factory=nullptr;IDWriteFontCollection *collection=nullptr;
 HRESULT hr=DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED,__uuidof(IDWriteFactory),reinterpret_cast<IUnknown**>(&factory));
 if(SUCCEEDED(hr))hr=factory->GetSystemFontCollection(&collection);
 std::wstring result;
 if(SUCCEEDED(hr))for(UINT32 i=0;i<collection->GetFontFamilyCount();i++){
  IDWriteFontFamily *family=nullptr;IDWriteFont *font=nullptr;IDWriteFont1 *font1=nullptr;IDWriteLocalizedStrings *names=nullptr;
  if(SUCCEEDED(collection->GetFontFamily(i,&family))&&SUCCEEDED(family->GetFirstMatchingFont(DWRITE_FONT_WEIGHT_NORMAL,DWRITE_FONT_STRETCH_NORMAL,DWRITE_FONT_STYLE_NORMAL,&font))&&SUCCEEDED(font->QueryInterface(__uuidof(IDWriteFont1),reinterpret_cast<void**>(&font1)))&&font1->IsMonospacedFont()&&SUCCEEDED(family->GetFamilyNames(&names))){
   UINT32 index=0,length=0;BOOL exists=FALSE;names->FindLocaleName(L"en-us",&index,&exists);if(!exists)index=0;
   if(SUCCEEDED(names->GetStringLength(index,&length))&&length>0&&length<=64){wchar_t name[65]={};if(SUCCEEDED(names->GetString(index,name,65))){result+=name;result+=L'\n';}}
  }
  drop(names);drop(font1);drop(font);drop(family);
 }
 drop(collection);drop(factory);if(FAILED(hr))return hr;
 if(result.size()+1>capacity)return HRESULT_FROM_WIN32(ERROR_INSUFFICIENT_BUFFER);
 memcpy(buffer,result.c_str(),(result.size()+1)*sizeof(wchar_t));return S_OK;
}
