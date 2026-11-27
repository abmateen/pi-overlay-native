# Third-party software

pi-overlay-native itself is MIT licensed (see `LICENSE`). Distribution bundles
also contain the component below, which needs its own notice.

## markdown-it 14.1.0

<https://github.com/markdown-it/markdown-it>

`markdown-it.min.js` is shipped next to the binary because the response panel
loads it at runtime from the executable's directory (`exeDir`). The minified file
keeps its `/*! markdown-it 14.1.0 … @license MIT */` header.

```
The MIT License (MIT)

Copyright (c) 2014 Vitaly Puzrin, Alex Kocharin.

Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files (the "Software"), to deal in
the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of
the Software, and to permit persons to whom the Software is furnished to do so,
subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS
FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER
IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN
CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```

## Not bundled

`pi` (`@earendil-works/pi-coding-agent`, MIT) is a runtime peer, not part of this
package: the extension is loaded by pi and the binary is spawned by it. Nothing
from pi's source is redistributed here.
