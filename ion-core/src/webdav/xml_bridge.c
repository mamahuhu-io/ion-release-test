/* Bounded, IO-free libxml2 SAX adapter. DAV semantics live in collection.zig. */
#include <libxml/parser.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
typedef int (*event_fn)(void *,int,const uint8_t *,size_t,const uint8_t *,size_t);
typedef struct { xmlParserCtxt *parser; event_fn event; void *user; int bad; int depth; size_t nodes,text; } Context;
static void stop(Context *c) { c->bad=1; xmlStopParser(c->parser); }
static void subset(void *ctx,const xmlChar *n,const xmlChar *p,const xmlChar *s) { (void)n;(void)p;(void)s;stop(ctx); }
static void start(void *ctx,const xmlChar *name,const xmlChar *prefix,const xmlChar *uri,int nns,const xmlChar **ns,int attrs,int defaults,const xmlChar **values) {
    (void)prefix;(void)ns;(void)defaults;(void)values; Context *c=ctx;
    if(++c->depth>12 || ++c->nodes>4096 || attrs>64 || nns>64 || !uri || !c->event(c->user,1,name,strlen((const char*)name),uri,strlen((const char*)uri)))stop(c);
}
static void end(void *ctx,const xmlChar *name,const xmlChar *prefix,const xmlChar *uri) {
    (void)prefix;(void)uri;Context *c=ctx;
    if(!c->event(c->user,2,name,strlen((const char*)name),NULL,0))stop(c);
    --c->depth;
}
static void characters(void *ctx,const xmlChar *text,int length) {
    Context *c=ctx; if(length<0 || (c->text+=(size_t)length)>65536 || !c->event(c->user,3,text,(size_t)length,NULL,0))stop(c);
}
static xmlParserErrors deny(void *ctx,const char *url,const char *id,xmlResourceType type,xmlParserInputFlags flags,xmlParserInput **out) {
    (void)url;(void)id;(void)type;(void)flags;Context *c=ctx;c->bad=1;*out=NULL;return XML_IO_LOAD_ERROR;
}
int ion_dav_xml_events(const uint8_t *bytes,size_t length,void *user,event_fn event) {
    if(!bytes || length==0 || length>65536 || !event)return 0;
    Context c={0};c.user=user;c.event=event;
    xmlSAXHandler sax={0};sax.initialized=XML_SAX2_MAGIC;
    sax.internalSubset=subset;sax.externalSubset=subset;sax.startElementNs=start;sax.endElementNs=end;
    sax.characters=characters;sax.cdataBlock=characters;
    c.parser=xmlCreatePushParserCtxt(&sax,&c,NULL,0,NULL);if(!c.parser)return 0;
    xmlCtxtSetResourceLoader(c.parser,deny,&c);
    int options=xmlCtxtSetOptions(c.parser,XML_PARSE_NO_XXE|XML_PARSE_NONET|XML_PARSE_NOERROR|XML_PARSE_NOWARNING);
    int rc=options?1:xmlParseChunk(c.parser,(const char*)bytes,(int)length,1);
    const xmlChar *encoding=xmlCtxtGetDeclaredEncoding(c.parser);
    int utf8=!encoding || xmlStrcasecmp(encoding,(const xmlChar*)"UTF-8")==0;
    int valid=rc==0 && !c.bad && c.depth==0 && utf8;
    xmlFreeParserCtxt(c.parser);return valid;
}
