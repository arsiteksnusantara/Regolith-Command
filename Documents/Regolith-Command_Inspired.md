### 1. Trench Command: Abyssal Ops (Eksplorasi Palung Laut Dalam)

Mengendalikan wahana selam nirawak (*ROV/AUV*) dari kapal riset permukaan untuk memetakan palung laut dalam, mengambil sampel biologis di sekitar ventilasi hidrotermal, dan memperbaiki kabel bawah laut yang putus.

* **Batimetri & Tekanan Hidrostatis:** Peta kontur ketinggian dibalik menjadi kedalaman laut. Semakin dalam Anda menyelam, tekanan air meremas lambung (*hull integrity*) dan mempercepat kebocoran jika wahana pernah membentur karang.
* **Latensi Akustik & Bayangan Sonar:** Gelombang radio tidak menembus air, sehingga perintah dikirim lewat modem akustik dengan jeda latensi sesuai jarak. Punggungan gunung bawah laut memblokir sinyal (*acoustic shadow*) persis seperti sistem LOS satelit, memaksa Anda mencari titik terbuka untuk mengirim data.
* **Arus Laut & Ventilasi Vulkanik:** Arus bawah laut mendorong wahana melenceng dari jalur rencana (*drift*), sementara ventilasi hidrotermal menghasilkan panas ekstrem yang dapat melelehkan sensor jika Anda memarkir wahana terlalu dekat.
* **Energi Tanpa Matahari & Sistem Pemberat (*Ballast*):** Tidak ada panel surya—Anda bergantung penuh pada baterai internal. Anda harus merencanakan rute pulang menuju *docking buoy* di kedalaman dangkal, atau melepas pemberat darurat (*emergency ballast drop*) untuk naik paksa ke permukaan dengan risiko kehilangan sampel.



---

### 2. Sievert Protocol (Pemulihan Robot di Zona Radiasi)

Memimpin robot berantai khusus ke dalam kompleks reaktor nuklir yang runtuh untuk menutup katup pendingin, mengambil kotak hitam, dan memetakan kebocoran isotop di zona yang mustahil dimasuki manusia.

* **Bayangan sebagai Pelindung (*Radiation Shadow*):** Membalik logika bayangan matahari—di sini, paparan langsung dari sumber radiasi justru mematikan, sehingga Anda merancang rute *waypoint* dengan merapat ke "bayangan" tembok beton tebal untuk melindungi komputer inti.
* **Akumulasi Dosis & Kerusakan Elektronik (*Bit-Flip*):** Radiasi tidak langsung menghancurkan robot, tetapi menumpuk dosis (Sievert) yang memicu gangguan telemetri, perintah antrean yang korup secara acak, hingga padamnya sensor kamera dan LiDAR satu per satu.
* **Jaringan *Relay Beacon*:** Dinding beton yang melindungi Anda dari radiasi juga memblokir sinyal kendali. Robot membawa *repeater* terbatas untuk dijatuhkan di persimpangan koridor demi memantulkan sinyal RF hingga ke ruang inti.
* **Dilema Perisai Timbal vs. Baterai:** Sistem *upgrade* R&D menuntut kompromi nyata—menambah pelat timbal (*lead shielding*) memang memperlambat kerusakan CPU, tetapi menambah bobot robot sehingga daya motor dan baterai terkuras jauh lebih cepat.



---

### 3. Pyro-Line (Komando Pemadam Kebakaran Otonom)

Bertindak sebagai koordinator armada kecil (2–3 unit) kendaraan berat pemadam nirawak (*tracked fire-dozer* dan drone pengintai) untuk membendung kebakaran hutan di pegunungan berangin dari pos komando bergerak.

* **Bahaya Dinamis Berbasis Kontur:** Peta kemiringan lereng dan kontur tidak lagi pasif—api merambat jauh lebih cepat ke arah lereng menanjak dan mengikuti arah angin, memaksa Anda membaca topografi untuk memprediksi jalur api 30 menit ke depan.
* **Filter Asap & Risiko *Overheat*:** Menggantikan debu panel surya dan ancaman suhu beku, asap pekat perlahan menyumbat filter udara mesin sehingga suhu inti melonjak tajam. Unit harus mundur ke area bersih untuk melakukan *purge* filter sebelum mesin macet.
* **Gali Sekat Bakar (*Firebreak*) & Suplai Air:** Menggantikan aksi pengeboran, Anda memerintahkan *dozer* menggali parit tanah untuk memutus rambatan api atau menyemprotkan cairan pemadam (*retardant*) yang tangkinya terbatas dan wajib diisi ulang di pos suplai.
* **Perubahan Angin & Gangguan Sinyal Asap:** Kolom asap tebal melemahkan sinyal drone pengintai, sementara perubahan arah angin mendadak memaksa Anda segera membatalkan antrean *waypoint* lama dan mengevakuasi unit sebelum terkepung kepungan api.



---

Dari ketiga konsep di atas, mana yang paling menarik untuk dieksplorasi lebih lanjut—misalnya dibuatkan rancangan *core loop* dan daftar perubahan modul simulasi agar bisa memanfaatkan ulang sebagian besar arsitektur *engine* yang sudah Anda bangun?
