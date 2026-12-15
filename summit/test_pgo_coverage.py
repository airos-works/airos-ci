"""Run with python3 summit/test_pgo_coverage.py."""
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest


class CoverageTest(unittest.TestCase):
    def test_counts_the_objects_shipped_in_the_engine(self):
        web = 'Source/WebCore/CMakeFiles/WebCore.dir/'
        derived = web + '__/__/WebCore/DerivedSources/'
        jsc = 'Source/JavaScriptCore/CMakeFiles/'
        paths = {
            web + 'bindings/js/IDL.cpp.o': True,
            derived + 'unified-sources/UnifiedSource-JSBindings-2.cpp.o': True,
            derived + 'JSDOMWindow+FetchLater.cpp.o': False,
            jsc + 'JavaScriptCore.dir/llint/LLIntData.cpp.o': True,
            jsc + 'LowLevelInterpreterLib.dir/llint/LowLevelInterpreter.cpp.o': True,
            jsc + 'LLIntOffsetsExtractor.dir/llint/LLIntOffsetsExtractor.cpp.o': False,
            jsc + 'LLIntSettingsExtractor.dir/llint/LLIntSettingsExtractor.cpp.o': False,
        }
        with TemporaryDirectory() as directory:
            build = Path(directory)
            (build / 'build.ninja').write_text(''.join(f'build {obj}: CXX input.cpp\n' for obj in paths))
            for obj, trained in paths.items():
                counter = build / (obj[:-2].replace('/', '#') + '.gcda')
                counter.write_bytes(b'adcg' if trained else b'')
            script = Path(__file__).with_name('pgo-coverage.py')
            output = subprocess.check_output([sys.executable, script, build, build], text=True)
        self.assertIn('WebCore: 2/3 objects, bindings 2/3', output)
        self.assertIn('no counters for WebCore bindings: JSDOMWindow+FetchLater.cpp.o', output)
        self.assertIn('JavaScriptCore: 2/2 objects, llint 2/2', output)
        self.assertNotIn('Extractor', output)


if __name__ == '__main__':
    unittest.main()
