# Models that come with the app

Both run on your Mac and send nothing anywhere.

## `VoiceCheck.mlmodelc`: whose voice is it?

[ReDimNet2+](https://huggingface.co/lab260/redimnet2-plus) by LAB260, [Apache License 2.0](VoiceCheck-LICENSE.txt), built on [ReDimNet2](https://github.com/PalabraAI/redimnet2) (code: MIT).

Changed for Aurafall: converted to Core ML for 2 seconds of 16 kHz sound, weights rounded to 8 bits, and the average voice taken off the result.
That average comes from recordings of [LibriSpeech](https://www.openslr.org/12) and the [AMI corpus](https://groups.inf.ed.ac.uk/ami/corpus/) (both CC BY 4.0); none of them are in here.

## `SpeechDetector.mlmodelc`: is anybody speaking?

[Silero VAD](https://github.com/snakers4/silero-vad) 6 in [FluidInference's Core ML version](https://huggingface.co/FluidInference/silero-vad-coreml), unchanged. Both MIT:

> Copyright (c) 2020-present Silero Team
>
> Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:
>
> The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.
>
> THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
