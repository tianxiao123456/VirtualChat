# Offline NLTK English voice preprocessing data
Source: https://github.com/nltk/nltk_data/blob/gh-pages/index.xml

- averaged_perceptron_tagger_eng.zip (JSON, MIT): SHA-256 6025f530624335c67d6547d44757b357b4e79bae030a0383e9887a92c1718f0b. Extracted JSON used by NLTK 3.10.
- averaged_perceptron_tagger.zip: SHA-256 e1f13cf2532daadfd6f3bc481a49859f0b8ea6432ccdcd83e6a49a5f19008de9. Kept compressed solely to satisfy g2p_en's legacy resource-presence check; VirtualChat does not load its pickle. MIT (see LICENSE-tagger.txt).
- cmudict.zip: SHA-256 d07cca47fd72ad32ea9d8ad1219f85301eeaf4568f8b6b73747506a71fb5afd6. Carnegie Mellon Pronouncing Dictionary, Copyright 1998 Carnegie Mellon University. Use for research or commercial purposes is unrestricted; source acknowledgment appreciated by authors.
The app sets NLTK_DATA to this directory and the private local runtime directory. No speech text is sent to the data provider.
